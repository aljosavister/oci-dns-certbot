"""Regression tests for the OCI dns-lexicon pagination compatibility patch."""

from __future__ import annotations

import os
from unittest import TestCase, main
from unittest.mock import Mock, call, patch

import requests
from lexicon._private.providers.oci import Provider
from lexicon.exceptions import LexiconError


def response(payload, next_page: str | None = None) -> Mock:
    result = Mock()
    result.content = b"{}"
    result.headers = {} if next_page is None else {"opc-next-page": next_page}
    result.json.return_value = payload
    return result


class OciPaginationPatchTests(TestCase):
    def setUp(self) -> None:
        self.provider = Provider.__new__(Provider)
        self.provider.endpoint = "https://dns.example.test/20180115"
        self.provider._signer = object()
        self.environment = patch.dict(os.environ, {"OCI_REQUEST_TIMEOUT_SECONDS": "60"})
        self.environment.start()
        self.addCleanup(self.environment.stop)

    def test_patch_with_next_page_header_is_not_replayed(self) -> None:
        patch_response = response({"items": [{"operation": "REMOVE"}]}, "ignored")

        with patch("requests.request", return_value=patch_response) as request:
            result = self.provider._request(
                "PATCH", "/zones/example/records", {"items": [{"operation": "REMOVE"}]}
            )

        self.assertEqual(result, {"items": [{"operation": "REMOVE"}]})
        self.assertEqual(request.call_count, 1)
        self.assertEqual(request.call_args.kwargs["auth"], self.provider._signer)
        self.assertEqual(request.call_args.kwargs["params"], {})

    def test_get_combines_all_pages_with_the_signer(self) -> None:
        responses = [
            response({"items": [{"id": 1}], "metadata": "first"}, "page-2"),
            response({"items": [{"id": 2}]}, "page-3"),
            response({"items": [{"id": 3}]}),
        ]
        original_params = {"limit": 100, "rtype": "TXT"}

        with patch("requests.request", side_effect=responses) as request:
            result = self.provider._request(
                "GET", "/zones/example/records", query_params=original_params
            )

        self.assertEqual(
            result,
            {"items": [{"id": 1}, {"id": 2}, {"id": 3}], "metadata": "first"},
        )
        self.assertEqual(original_params, {"limit": 100, "rtype": "TXT"})
        self.assertEqual(
            request.call_args_list,
            [
                call(
                    "GET",
                    "https://dns.example.test/20180115/zones/example/records",
                    params={"limit": 100, "rtype": "TXT"},
                    auth=self.provider._signer,
                    json=None,
                    timeout=60.0,
                ),
                call(
                    "GET",
                    "https://dns.example.test/20180115/zones/example/records",
                    params={"limit": 100, "rtype": "TXT", "page": "page-2"},
                    auth=self.provider._signer,
                    json=None,
                    timeout=60.0,
                ),
                call(
                    "GET",
                    "https://dns.example.test/20180115/zones/example/records",
                    params={"limit": 100, "rtype": "TXT", "page": "page-3"},
                    auth=self.provider._signer,
                    json=None,
                    timeout=60.0,
                ),
            ],
        )

    def test_repeated_page_token_fails_instead_of_looping(self) -> None:
        with patch("requests.request", return_value=response({"items": []}, "same")) as request:
            with self.assertRaisesRegex(LexiconError, "repeated a page token"):
                self.provider._request("GET", "/zones")
        self.assertEqual(request.call_count, 2)

    def test_timeout_is_configurable_and_propagates_on_later_pages(self) -> None:
        with patch.dict(os.environ, {"OCI_REQUEST_TIMEOUT_SECONDS": "2.5"}):
            with patch("requests.request", side_effect=[
                response({"items": []}, "second"), requests.Timeout("read timed out")
            ]) as request:
                with self.assertRaises(requests.Timeout):
                    self.provider._request("GET", "/zones")
        self.assertEqual(request.call_count, 2)
        self.assertTrue(all(c.kwargs["timeout"] == 2.5 for c in request.call_args_list))

    def test_invalid_timeouts_fail_before_any_request(self) -> None:
        for value in ("0", "-1", "nan", "inf", "invalid"):
            with self.subTest(value=value), patch.dict(os.environ, {"OCI_REQUEST_TIMEOUT_SECONDS": value}):
                with patch("requests.request") as request:
                    with self.assertRaisesRegex(LexiconError, "positive finite number"):
                        self.provider._request("PATCH", "/zones")
                request.assert_not_called()


if __name__ == "__main__":
    main()
