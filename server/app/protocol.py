"""The client and server contract constants.

The protocol version changes only when a client built for the previous
version can no longer sync correctly. Error codes are stable snake_case
identifiers: clients map them to localized messages, so a code is never
renamed once released.
"""

from datetime import datetime
from enum import StrEnum

from fastapi import Header
from pydantic import BaseModel, Field
from starlette.background import BackgroundTask

PROTOCOL_VERSION = 1
PROTOCOL_HEADER = "Tildeck-Protocol"


class ErrorCode(StrEnum):
    database_unavailable = "database_unavailable"
    unsupported_protocol = "unsupported_protocol"
    # Registration.
    registration_closed = "registration_closed"
    registration_needs_email = "registration_needs_email"
    registration_invite_required = "registration_invite_required"
    invalid_invite = "invalid_invite"
    email_taken = "email_taken"
    invalid_email = "invalid_email"
    # Sign-in, devices, and tokens.
    invalid_credentials = "invalid_credentials"
    account_disabled = "account_disabled"
    unauthorized = "unauthorized"
    account_deletion_scheduled = "account_deletion_scheduled"
    deletion_not_scheduled = "deletion_not_scheduled"
    deletion_days_changed = "deletion_days_changed"
    device_pending = "device_pending"
    device_revoked = "device_revoked"
    device_not_found = "device_not_found"
    invalid_token = "invalid_token"
    wrong_approval_code = "wrong_approval_code"
    token_expired = "token_expired"
    recovery_failed = "recovery_failed"
    # Two-factor sign-in: the key was right, and a code is needed too.
    totp_required = "totp_required"
    totp_not_enabled = "totp_not_enabled"
    totp_already_enabled = "totp_already_enabled"
    totp_setup_required = "totp_setup_required"
    totp_required_by_server = "totp_required_by_server"
    rate_limited = "rate_limited"
    invalid_request = "invalid_request"
    # Email.
    email_unavailable = "email_unavailable"
    email_not_verified = "email_not_verified"
    # Relay agents.
    relay_disabled = "relay_disabled"
    relay_agent_not_found = "relay_agent_not_found"
    relay_agent_offline = "relay_agent_offline"
    relay_address_not_allowed = "relay_address_not_allowed"
    relay_address_unreachable = "relay_address_unreachable"
    relay_too_many_agents = "relay_too_many_agents"
    relay_too_many_connections = "relay_too_many_connections"
    teams_disabled = "teams_disabled"
    team_not_found = "team_not_found"
    team_changed = "team_changed"
    team_event_refused = "team_event_refused"
    team_limit_reached = "team_limit_reached"
    team_role_required = "team_role_required"
    team_member_exists = "team_member_exists"
    team_member_not_found = "team_member_not_found"
    team_invitation_not_found = "team_invitation_not_found"
    team_last_owner = "team_last_owner"
    team_owner_cannot_leave = "team_owner_cannot_leave"
    member_keys_missing = "member_keys_missing"
    shared_vault_not_found = "shared_vault_not_found"
    shared_vault_changed = "shared_vault_changed"
    shared_vault_full = "shared_vault_full"
    backups_disabled = "backups_disabled"
    backup_too_many_destinations = "backup_too_many_destinations"
    backup_destination_not_found = "backup_destination_not_found"
    backup_file_missing = "backup_file_missing"
    backup_unreachable = "backup_unreachable"
    backup_sign_in_refused = "backup_sign_in_refused"
    backup_certificate_refused = "backup_certificate_refused"
    backup_host_key_changed = "backup_host_key_changed"
    backup_failed = "backup_failed"
    # Admin panel.
    setup_not_needed = "setup_not_needed"
    invalid_setup_token = "invalid_setup_token"
    invalid_totp = "invalid_totp"
    csrf_failed = "csrf_failed"
    setting_locked = "setting_locked"
    smtp_password_required = "smtp_password_required"
    not_found = "not_found"


class ErrorBody(BaseModel):
    error: ErrorCode
    erase_at: datetime | None = Field(
        default=None, description="With account_deletion_scheduled: when the account's data is erased for good"
    )
    deletion_days: int | None = Field(
        default=None, description="With deletion_days_changed: days a deleted account can be restored now"
    )


class ApiError(Exception):
    def __init__(
        self,
        status_code: int,
        code: ErrorCode,
        *,
        erase_at: datetime | None = None,
        deletion_days: int | None = None,
        after_answer: BackgroundTask | None = None,
    ):
        super().__init__(code.value)
        self.status_code = status_code
        self.body = ErrorBody(error=code, erase_at=erase_at, deletion_days=deletion_days)
        self.after_answer = after_answer


def require_protocol(tildeck_protocol: int | None = Header(default=None, alias=PROTOCOL_HEADER)) -> None:
    """Router dependency for the account, device, and sync APIs. The health
    and identity endpoints stay open to any client, so an old app can still
    learn which version the server speaks."""
    if tildeck_protocol != PROTOCOL_VERSION:
        raise ApiError(400, ErrorCode.unsupported_protocol)


def errors(*codes: tuple[int, str]) -> dict:
    """OpenAPI response entries for refusals with the stable error body."""
    return {status: {"model": ErrorBody, "description": description} for status, description in codes}
