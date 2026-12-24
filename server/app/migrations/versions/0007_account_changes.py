"""Scheduled deletion, address changes, and required two-factor sign-in.

Revision ID: 0007
Revises: 0006
"""

from typing import Sequence, Union

import sqlalchemy as sa
from alembic import op

revision: str = "0007"
down_revision: Union[str, None] = "0006"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.alter_column("audit_entries", "actor", type_=sa.Text(), existing_type=sa.String(length=200))
    op.add_column("accounts", sa.Column("erase_at", sa.DateTime(timezone=True), nullable=True))
    op.create_index("ix_accounts_erase_at", "accounts", ["erase_at"])
    op.add_column("devices", sa.Column("signed_in_at", sa.DateTime(timezone=True), nullable=True))
    op.add_column("email_tokens", sa.Column("new_email", sa.String(length=320), nullable=True))
    op.create_table(
        "milestones",
        sa.Column("name", sa.String(length=50), primary_key=True),
        sa.Column("reached_at", sa.DateTime(timezone=True), nullable=False),
    )


def downgrade() -> None:
    op.drop_table("milestones")
    op.execute("DELETE FROM email_tokens WHERE purpose = 'email'")
    op.drop_column("email_tokens", "new_email")
    op.drop_column("devices", "signed_in_at")
    op.execute("UPDATE accounts SET disabled_at = now() WHERE erase_at IS NOT NULL AND disabled_at IS NULL")
    op.drop_index("ix_accounts_erase_at", table_name="accounts")
    op.drop_column("accounts", "erase_at")
    op.alter_column(
        "audit_entries",
        "actor",
        type_=sa.String(length=200),
        existing_type=sa.Text(),
        postgresql_using="left(actor, 200)",
    )
