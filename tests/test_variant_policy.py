"""Variant password policy: minimum length 15 and a symbol is required.

Runs in CI (job "password-policy"). The same rule is enforced by PostgreSQL
(credcheck), ClickHouse (password_complexity) and ops/gen-password.py.
"""

import pytest
from fastapi.testclient import TestClient

from app.main import create_app
from app.security import check_password

MIN_LENGTH = 15  # variant password_min_length


@pytest.mark.parametrize(
    "password",
    [
        "Sh0rt!Passw0rd",  # 14 chars: too short for the variant
        "NoSymbolPassw0rd2026",  # no symbol
        "p@ssw0rd",  # common
        "alllowercase-but-long-1",  # no upper case
    ],
)
def test_weak_passwords_rejected(password):
    assert check_password(password, MIN_LENGTH)["ok"] is False


def test_strong_password_accepted():
    assert check_password("Helpdesk-Tick3t!2026", MIN_LENGTH)["ok"] is True


def test_api_uses_variant_min_length(tmp_path, monkeypatch):
    monkeypatch.setenv("SECRET_KEY", "x" * 40)
    monkeypatch.setenv("DB_URL", "sqlite://")
    monkeypatch.setenv("BUCKET", str(tmp_path))
    monkeypatch.setenv("PASSWORD_MIN_LENGTH", str(MIN_LENGTH))
    with TestClient(create_app()) as c:
        r = c.post("/api/admin/check-password", json={"password": "Sh0rt!Passw0rd"}).json()
        assert r["min_length"] == MIN_LENGTH
        assert r["rules"]["min_length"] is False
        assert c.post("/api/admin/check-password", json={"password": "Helpdesk-Tick3t!2026"}).json()["ok"]


def test_generated_secrets_meet_policy():
    import importlib.util
    import pathlib

    path = pathlib.Path(__file__).parent.parent / "ops" / "gen-password.py"
    spec = importlib.util.spec_from_file_location("genpw", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    for _ in range(200):
        assert check_password(mod.generate(), MIN_LENGTH)["ok"]
