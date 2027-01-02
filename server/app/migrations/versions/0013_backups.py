import sqlalchemy as sa
from alembic import op

revision = "0013"
down_revision = "0012"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "backup_destinations",
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("account_id", sa.String(36), sa.ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False),
        sa.Column("options_encrypted", sa.Text(), nullable=False),
        sa.Column("keep", sa.Integer(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.func.now(), nullable=False),
        sa.Column("attempted_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("retry_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("waiting_since", sa.DateTime(timezone=True), nullable=True),
        sa.Column("last_error", sa.String(100), nullable=True),
        sa.Column("cleaning_retry_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("failure_mailed_at", sa.DateTime(timezone=True), nullable=True),
    )
    op.create_index("ix_backup_destinations_account", "backup_destinations", ["account_id"])
    op.create_table(
        "backup_files",
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column(
            "destination_id",
            sa.String(36),
            sa.ForeignKey("backup_destinations.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("name", sa.String(100), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("size", sa.BigInteger(), nullable=False),
        sa.Column("revision", sa.BigInteger(), nullable=False),
        sa.Column("wrap_hash", sa.String(64), nullable=False),
    )
    op.create_index("ix_backup_files_destination", "backup_files", ["destination_id", "created_at"])


def downgrade() -> None:
    raise NotImplementedError(
        "Database updates run forward only. To go back, restore the backup made before the upgrade: docs/deployment.md"
    )
