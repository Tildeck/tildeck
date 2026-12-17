import secrets
import traceback

import pytest
from sqlalchemy import text
from sqlalchemy.exc import DBAPIError

from app.db import engine


async def test_a_failed_statement_does_not_show_its_parameters():
    value = secrets.token_urlsafe(32)
    async with engine.connect() as conn:
        with pytest.raises(DBAPIError) as failure:
            await conn.execute(text("INSERT INTO missing_table VALUES (:value)"), {"value": value})
    shown = "".join(traceback.format_exception(failure.value))
    assert "INSERT INTO missing_table" in shown, "the failed statement is not in the error"
    assert value not in shown, "the error shows the statement's parameters"
