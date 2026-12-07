"""
Fixtures for the tests of the full-text search (/search).

The tests expect the test corpus (testdracor) to be loaded, as in the test
stack. They only read.

Run them with test/search.sh or directly:

    pytest test/search --api-base=http://localhost:8081/exist/restxq/v1
"""

import pytest
import requests

TIMEOUT = 60

CORPUS = "test"


def pytest_addoption(parser):
    parser.addoption(
        "--api-base",
        action="store",
        default="http://localhost:8081/exist/restxq/v1",
        help="base URL of the DraCor API (default: the test stack)",
    )


class API:
    def __init__(self, base):
        self.base = base.rstrip("/")

    def get(self, path, **kwargs):
        return requests.get(self.base + path, timeout=TIMEOUT, **kwargs)

    def get_url(self, url, **kwargs):
        return requests.get(url, timeout=TIMEOUT, **kwargs)

    def search(self, **params):
        return self.get("/search", params=params)


@pytest.fixture(scope="session")
def api(request):
    api = API(request.config.getoption("--api-base"))
    try:
        response = api.get(f"/corpora/{CORPUS}")
        response.raise_for_status()
    except requests.RequestException as error:
        pytest.exit(
            f"No DraCor API with the {CORPUS} corpus at {api.base}: {error}",
            returncode=1,
        )
    return api
