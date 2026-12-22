# Copyright 2021 Google LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#      http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""
Userservice manages user account creation, user login, and related tasks
"""

import atexit
from collections import defaultdict, deque
from datetime import datetime, timedelta
import logging
import os
import sys
import re
import threading
import time

import bcrypt
import jwt
from flask import Flask, jsonify, request
import bleach
from sqlalchemy.exc import OperationalError, SQLAlchemyError

from opentelemetry import trace
from opentelemetry.sdk.trace.export import BatchSpanProcessor
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.propagate import set_global_textmap
from opentelemetry.exporter.cloud_trace import CloudTraceSpanExporter
from opentelemetry.propagators.cloud_trace_propagator import CloudTraceFormatPropagator
from opentelemetry.instrumentation.flask import FlaskInstrumentor

from db import UserDb


class _SlidingWindowLimiter:
    """Thread-safe in-memory sliding window rate limiter."""

    def __init__(self, max_attempts, window_secs):
        self._max_attempts = max_attempts
        self._window_secs = window_secs
        self._lock = threading.Lock()
        self._events = defaultdict(deque)

    def _prune(self, key, now):
        timestamps = self._events[key]
        while timestamps and now - timestamps[0] >= self._window_secs:
            timestamps.popleft()
        return timestamps

    def is_limited(self, key, record=False):
        """Check if key has reached max_attempts within the window."""
        now = time.monotonic()
        with self._lock:
            timestamps = self._prune(key, now)
            if len(timestamps) >= self._max_attempts:
                return True
            if record:
                timestamps.append(now)
            return False

    def record(self, key):
        """Record an event for key."""
        now = time.monotonic()
        with self._lock:
            timestamps = self._prune(key, now)
            timestamps.append(now)

    def clear(self, key):
        """Clear recorded events for key."""
        with self._lock:
            self._events.pop(key, None)


def _get_client_ip():
    """Return the client IP address, honoring X-Forwarded-For if set."""
    forwarded_for = request.headers.get('X-Forwarded-For', '')
    if forwarded_for:
        return forwarded_for.split(',')[0].strip()
    return request.remote_addr or 'unknown'


def create_app():
    """Flask application factory to create instances
    of the Userservice Flask App
    """
    app = Flask(__name__)

    # Disabling unused-variable for lines with route decorated functions
    # as pylint thinks they are unused
    # pylint: disable=unused-variable

    # Rate-limiting state (sliding window)
    login_limiter = _SlidingWindowLimiter(
        int(os.environ.get('LOGIN_RATE_LIMIT_MAX_ATTEMPTS', '10')),
        int(os.environ.get('LOGIN_RATE_LIMIT_WINDOW_SECONDS', '60')),
    )
    signup_limiter = _SlidingWindowLimiter(
        int(os.environ.get('SIGNUP_RATE_LIMIT_MAX_ATTEMPTS', '30')),
        int(os.environ.get('SIGNUP_RATE_LIMIT_WINDOW_SECONDS', '60')),
    )
    dummy_password_hash = bcrypt.hashpw(b'dummy-password', bcrypt.gensalt())

    @app.route('/version', methods=['GET'])
    def version():
        """
        Service version endpoint
        """
        return app.config['VERSION'], 200

    @app.route('/ready', methods=['GET'])
    def readiness():
        """
        Readiness probe
        """
        return 'ok', 200

    @app.route('/users', methods=['POST'])
    def create_user():
        """Create a user record.

        Fails if that username already exists.

        Generates a unique accountid.

        request fields:
        - username
        - password
        - password-repeat
        - firstname
        - lastname
        - birthday
        - timezone
        - address
        - state
        - zip
        - ssn
        """
        client_ip = _get_client_ip()
        if signup_limiter.is_limited(client_ip, record=True):
            app.logger.warning("Rate limit exceeded on /users for IP %s.", client_ip)
            return 'too many requests', 429

        try:
            app.logger.debug('Sanitizing input.')
            req = {k: bleach.clean(v) for k, v in request.form.items()}
            __validate_new_user(req)
            # Check if user already exists
            if users_db.get_user(req['username']) is not None:
                app.logger.warning("Signup attempt for existing username.")
                raise UserWarning('unable to create user')

            # Create password hash with salt
            app.logger.debug("Creating password hash.")
            password = req['password']
            salt = bcrypt.gensalt()
            passhash = bcrypt.hashpw(password.encode('utf-8'), salt)

            accountid = users_db.generate_accountid()

            # Create user data to be added to the database
            user_data = {
                'accountid': accountid,
                'username': req['username'],
                'passhash': passhash,
                'firstname': req['firstname'],
                'lastname': req['lastname'],
                'birthday': req['birthday'],
                'timezone': req['timezone'],
                'address': req['address'],
                'state': req['state'],
                'zip': req['zip'],
                'ssn': req['ssn'],
            }
            # Add user_data to database
            app.logger.debug("Adding user to the database")
            users_db.add_user(user_data)
            app.logger.info("Successfully created user.")

        except UserWarning as warn:
            app.logger.error("Error creating new user: %s", str(warn))
            return str(warn), 400
        except NameError as err:
            app.logger.error("Error creating new user: %s", str(err))
            return str(err), 409
        except SQLAlchemyError as err:
            app.logger.error("Error creating new user: %s", str(err))
            return 'failed to create user', 500

        return jsonify({}), 201

    def __validate_new_user(req):
        app.logger.debug('validating create user request: %s', str(req))
        # Check if required fields are filled
        fields = (
            'username',
            'password',
            'password-repeat',
            'firstname',
            'lastname',
            'birthday',
            'timezone',
            'address',
            'state',
            'zip',
            'ssn',
        )
        if any(f not in req for f in fields):
            raise UserWarning('missing required field(s)')
        if any(not bool(req[f] or req[f].strip()) for f in fields):
            raise UserWarning('missing value for input field(s)')

        # Verify username contains only 2-15 alphanumeric or underscore characters
        if not re.match(r"\A[a-zA-Z0-9_]{2,15}\Z", req['username']):
            raise UserWarning('username must contain 2-15 alphanumeric characters or underscores')
        # Check if passwords match
        if not req['password'] == req['password-repeat']:
            raise UserWarning('passwords do not match')

    @app.route('/login', methods=['POST'])
    def login():
        """Login a user and return a JWT token

        Fails if username doesn't exist or password doesn't match hash

        token expiry time determined by environment variable

        request fields (form or JSON body):
        - username
        - password
        """
        app.logger.debug('Sanitizing login input.')
        body = request.get_json(silent=True) if request.is_json else request.form
        if not body:
            return 'invalid username or password', 401
        username = bleach.clean(body.get('username', ''))
        password = bleach.clean(body.get('password', ''))
        client_ip = _get_client_ip()

        if (login_limiter.is_limited(f'ip:{client_ip}') or
                login_limiter.is_limited(f'user:{username}')):
            app.logger.warning('Login rate limit exceeded for IP %s.', client_ip)
            return 'too many login attempts', 429

        # Get user data
        try:
            app.logger.debug('Getting the user data.')
            user = users_db.get_user(username)
            if user is None:
                # Run bcrypt against a dummy hash to avoid timing-based enumeration
                bcrypt.checkpw(password.encode('utf-8'), dummy_password_hash)
                raise PermissionError('invalid username or password')

            # Validate the password
            app.logger.debug('Validating the password.')
            if not bcrypt.checkpw(password.encode('utf-8'), user['passhash']):
                raise PermissionError('invalid username or password')

            login_limiter.clear(f'user:{username}')

            full_name = '{} {}'.format(user['firstname'], user['lastname'])
            exp_time = datetime.utcnow() + timedelta(seconds=app.config['EXPIRY_SECONDS'])
            payload = {
                'user': username,
                'acct': user['accountid'],
                'name': full_name,
                'iat': datetime.utcnow(),
                'exp': exp_time,
            }
            app.logger.debug('Creating jwt token.')
            token = jwt.encode(payload, app.config['PRIVATE_KEY'], algorithm='RS256')
            app.logger.info('Login Successful.')
            return jsonify({'token': token}), 200

        except PermissionError as err:
            login_limiter.record(f'ip:{client_ip}')
            login_limiter.record(f'user:{username}')
            app.logger.warning('Failed login attempt from IP %s.', client_ip)
            return str(err), 401
        except SQLAlchemyError as err:
            app.logger.error('Error logging in: %s', str(err))
            return 'failed to retrieve user information', 500

    @atexit.register
    def _shutdown():
        """Executed when web app is terminated."""
        app.logger.info("Stopping userservice.")

    # Set up logger
    app.logger.handlers = logging.getLogger('gunicorn.error').handlers
    app.logger.setLevel(logging.getLogger('gunicorn.error').level)
    app.logger.info('Starting userservice.')

    # Set up tracing and export spans to Cloud Trace.
    if os.environ['ENABLE_TRACING'] == "true":
        app.logger.info("✅ Tracing enabled.")
        # Set up tracing and export spans to Cloud Trace
        trace.set_tracer_provider(TracerProvider())
        cloud_trace_exporter = CloudTraceSpanExporter()
        trace.get_tracer_provider().add_span_processor(
            BatchSpanProcessor(cloud_trace_exporter)
        )
        set_global_textmap(CloudTraceFormatPropagator())
        FlaskInstrumentor().instrument_app(app)
    else:
        app.logger.info("🚫 Tracing disabled.")

    app.config['VERSION'] = os.environ.get('VERSION')
    app.config['EXPIRY_SECONDS'] = int(os.environ.get('TOKEN_EXPIRY_SECONDS'))
    app.config['PRIVATE_KEY'] = open(os.environ.get('PRIV_KEY_PATH'), 'r').read()
    app.config['PUBLIC_KEY'] = open(os.environ.get('PUB_KEY_PATH'), 'r').read()

    # Configure database connection
    try:
        users_db = UserDb(os.environ.get("ACCOUNTS_DB_URI"), app.logger)
    except OperationalError:
        app.logger.critical("users_db database connection failed")
        sys.exit(1)
    return app


if __name__ == "__main__":
    # Create an instance of flask server when called directly
    USERSERVICE = create_app()
    USERSERVICE.run()
