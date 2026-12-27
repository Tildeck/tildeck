import sqlalchemy as sa
from alembic import op

revision = "0010"
down_revision = "0009"
branch_labels = None
depends_on = None


def _id(name: str, **options) -> sa.Column:
    return sa.Column(name, sa.String(length=36), nullable=False, **options)


def _time(name: str, **options) -> sa.Column:
    return sa.Column(name, sa.DateTime(timezone=True), **options)


def _team() -> sa.Column:
    return sa.Column("team_id", sa.String(length=44), sa.ForeignKey("teams.id", ondelete="CASCADE"), nullable=False)


def _vault() -> sa.Column:
    return _id("vault_id")


def _of_vault() -> sa.ForeignKeyConstraint:
    return sa.ForeignKeyConstraint(["vault_id"], ["shared_vaults.id"], ondelete="CASCADE")


def upgrade() -> None:
    op.create_table("restore_number", _id("value", primary_key=True))
    op.execute("INSERT INTO restore_number (value) VALUES (gen_random_uuid()::text)")
    op.create_table(
        "teams",
        sa.Column("id", sa.String(length=44), primary_key=True),
        _id("created_by"),
        _time("created_at", server_default=sa.func.now(), nullable=False),
        _time("deleted_at", nullable=True),
    )
    op.create_index("ix_teams_created_by", "teams", ["created_by"])
    op.create_table(
        "team_events",
        _team(),
        sa.Column("number", sa.Integer(), nullable=False),
        sa.Column("event", sa.LargeBinary(), nullable=False),
        sa.Column("signature", sa.LargeBinary(), nullable=False),
        sa.PrimaryKeyConstraint("team_id", "number"),
    )
    op.create_table(
        "team_members",
        _team(),
        _id("account_id"),
        sa.Column("removed_by_event", sa.Integer(), nullable=True),
        _time("left_at", nullable=True),
        sa.PrimaryKeyConstraint("team_id", "account_id"),
    )
    op.create_index("ix_team_members_account", "team_members", ["account_id"])
    op.create_table(
        "team_invitations",
        _id("id", primary_key=True),
        _team(),
        sa.Column("email", sa.String(length=320), nullable=False),
        _id("invited_by"),
        _time("created_at", server_default=sa.func.now(), nullable=False),
        _time("expires_at", nullable=False),
        sa.Column("accepted_by", sa.String(length=36), nullable=True),
        _time("closed_at", nullable=True),
        sa.ForeignKeyConstraint(["invited_by"], ["accounts.id"], ondelete="CASCADE"),
        sa.ForeignKeyConstraint(["accepted_by"], ["accounts.id"], ondelete="CASCADE"),
    )
    op.create_index("ix_team_invitations_email", "team_invitations", ["email"])
    op.create_index("ix_team_invitations_invited_by", "team_invitations", ["invited_by"])
    op.create_table(
        "shared_vaults",
        _id("id", primary_key=True),
        _team(),
        sa.Column("revision", sa.BigInteger(), nullable=False),
    )
    op.create_index("ix_shared_vaults_team_id", "shared_vaults", ["team_id"])
    op.create_table(
        "shared_vault_keys",
        _vault(),
        _id("account_id"),
        sa.Column("sealed_key", sa.String(length=108), nullable=False),
        _of_vault(),
        sa.PrimaryKeyConstraint("vault_id", "account_id"),
    )
    op.create_table(
        "shared_vault_notices",
        _vault(),
        _id("account_id"),
        _id("given_by"),
        sa.Column("stays_as_reader", sa.Boolean(), nullable=False),
        _of_vault(),
        sa.PrimaryKeyConstraint("vault_id", "account_id", "given_by"),
    )
    op.create_table(
        "shared_records",
        _vault(),
        _id("id"),
        sa.Column("version", sa.Integer(), nullable=False),
        sa.Column("revision", sa.BigInteger(), nullable=False),
        sa.Column("deleted", sa.Boolean(), nullable=False),
        sa.Column("nonce", sa.String(length=32), nullable=False),
        sa.Column("ct", sa.Text(), nullable=False),
        _id("author"),
        sa.Column("signature", sa.String(length=88), nullable=False),
        _time("updated_at", server_default=sa.func.now(), nullable=False),
        _of_vault(),
        sa.PrimaryKeyConstraint("vault_id", "id"),
    )
    op.create_index("ix_shared_records_vault_revision", "shared_records", ["vault_id", "revision"])


def downgrade() -> None:
    raise NotImplementedError(
        "Database updates run forward only. To go back, restore the backup made before the upgrade: docs/deployment.md"
    )
