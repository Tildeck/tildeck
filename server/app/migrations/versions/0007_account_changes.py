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
    raise NotImplementedError(
        "Database updates run forward only. To go back, restore the backup made before the upgrade: docs/deployment.md"
    )
