"""Safe pagination for the dns-lexicon OCI provider.

dns-lexicon 3.25.2 replays any request bearing ``opc-next-page``.  That is
unsafe for OCI PATCH/DELETE calls, and the replay also refers to an undefined
``Provider.auth`` attribute.  OCI list responses are objects with an ``items``
array, so only GET responses are paginated and their items are combined.
"""

from __future__ import annotations

import math
import os
from typing import Any

import requests

from lexicon.exceptions import LexiconError
from lexicon._private.providers.oci import Provider


def _merge_page_items(first: Any, next_page: Any) -> dict[str, Any]:
    """Combine OCI list-response pages without changing their other metadata."""
    if not isinstance(first, dict) or not isinstance(next_page, dict):
        raise LexiconError("OCI pagination returned a response that is not an object")

    first_items = first.get("items")
    next_items = next_page.get("items")
    if not isinstance(first_items, list) or not isinstance(next_items, list):
        raise LexiconError("OCI pagination response is missing an items list")

    merged = dict(first)
    merged["items"] = [*first_items, *next_items]
    return merged


def _request(
    self: Provider,
    action: str = "GET",
    url: str = "/",
    data: Any = None,
    query_params: dict[str, Any] | None = None,
) -> Any:
    """Issue OCI requests without replaying mutations as paginated reads."""
    method = action.upper()
    try:
        timeout = float(os.environ.get("OCI_REQUEST_TIMEOUT_SECONDS", "60"))
        if not math.isfinite(timeout) or timeout <= 0:
            raise ValueError
    except ValueError as exc:
        raise LexiconError("OCI_REQUEST_TIMEOUT_SECONDS must be a positive finite number") from exc
    if not data and method != "DELETE":
        data = {}

    params = dict(query_params or {})
    if not url.startswith(self.endpoint):
        url = self.endpoint + url

    response = requests.request(
        method,
        url,
        params=params,
        auth=self._signer,
        json=data if data else None,
        timeout=timeout,
    )
    response.raise_for_status()

    if not response.content:
        return None

    results = response.json()

    # OCI can return opc-next-page on a response to a mutation.  A PATCH or
    # DELETE must never be replayed merely because that header is present.
    if method != "GET":
        return results

    next_page = response.headers.get("opc-next-page")
    seen_pages: set[str] = set()
    while next_page:
        if next_page in seen_pages:
            raise LexiconError("OCI pagination repeated a page token; refusing to loop forever")
        seen_pages.add(next_page)
        page_params = dict(params)
        page_params["page"] = next_page
        response = requests.request(
            "GET",
            url,
            params=page_params,
            auth=self._signer,
            json=data if data else None,
            timeout=timeout,
        )
        response.raise_for_status()
        if not response.content:
            raise LexiconError("OCI pagination returned an empty response")

        results = _merge_page_items(results, response.json())
        next_page = response.headers.get("opc-next-page")

    return results


def apply() -> None:
    """Install the patch once, including when sitecustomize is re-imported."""
    if getattr(Provider, "_oci_dns_certbot_pagination_patch", False):
        return

    Provider._request = _request
    Provider._oci_dns_certbot_pagination_patch = True
