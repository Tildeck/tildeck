import sqlalchemy as sa
from alembic import op

revision = "0009"
down_revision = "0008"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "member_keys",
        sa.Column("account_id", sa.String(length=36), nullable=False),
        sa.Column("signing_key", sa.String(length=44), nullable=False),
        sa.Column("receiving_key", sa.String(length=44), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.func.now(), nullable=False),
        sa.ForeignKeyConstraint(["account_id"], ["accounts.id"], ondelete="CASCADE"),
        sa.PrimaryKeyConstraint("account_id"),
    )


def downgrade() -> None:
    raise NotImplementedError(
        "Database updates run forward only. To go back, restore the backup made before the upgrade: docs/deployment.md"
    )
