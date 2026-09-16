"""Regression tests for the OCI dns-lexicon pagination compatibility patch."""

from __future__ import annotations

from unittest import TestCase, main
from unittest.mock import Mock, call, patch

from lexicon._private.providers.oci import Provider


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
                ),
                call(
                    "GET",
                    "https://dns.example.test/20180115/zones/example/records",
                    params={"limit": 100, "rtype": "TXT", "page": "page-2"},
                    auth=self.provider._signer,
                    json=None,
                ),
                call(
                    "GET",
                    "https://dns.example.test/20180115/zones/example/records",
                    params={"limit": 100, "rtype": "TXT", "page": "page-3"},
                    auth=self.provider._signer,
                    json=None,
                ),
            ],
        )


if __name__ == "__main__":
    main()
