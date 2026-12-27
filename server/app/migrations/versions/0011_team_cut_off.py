import sqlalchemy as sa
from alembic import op

revision = "0011"
down_revision = "0010"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column("team_members", sa.Column("joined_at", sa.DateTime(timezone=True), nullable=True))
    op.add_column("team_members", sa.Column("cut_off_at", sa.DateTime(timezone=True), nullable=True))
    op.alter_column("team_invitations", "team_id", nullable=True)
    op.drop_constraint("team_invitations_team_id_fkey", "team_invitations", type_="foreignkey")
    op.create_foreign_key(
        "team_invitations_team_id_fkey", "team_invitations", "teams", ["team_id"], ["id"], ondelete="SET NULL"
    )


def downgrade() -> None:
    raise NotImplementedError(
        "Database updates run forward only. To go back, restore the backup made before the upgrade: docs/deployment.md"
    )
