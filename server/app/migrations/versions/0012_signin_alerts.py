import sqlalchemy as sa
from alembic import op

revision = "0012"
down_revision = "0011"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column("accounts", sa.Column("signin_failures_mailed_at", sa.DateTime(timezone=True), nullable=True))
    op.add_column("accounts", sa.Column("signin_codes_failed_mailed_at", sa.DateTime(timezone=True), nullable=True))


def downgrade() -> None:
    raise NotImplementedError(
        "Database updates run forward only. To go back, restore the backup made before the upgrade: docs/deployment.md"
    )
