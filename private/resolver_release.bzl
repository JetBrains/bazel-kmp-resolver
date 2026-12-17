"""The resolver release the extension downloads by default. Stamped by tools/release/stamp.sh when releasing."""

visibility(["//..."])

RESOLVER_VERSION = "0.4.0"

RESOLVER_SHA256 = {
    "linux_arm64": "3207ef235cae6707a6a3f47f964fda875246e947e4f13be81c1b55f87051eaa9",
    "linux_x64": "2e1ae8f826c62a9cdf0a694e8fe2dba408c3b771f9bbde9c0701aa0c8312b709",
    "macos_arm64": "67dc2d781e38975de4ad9c4facb2bf8d11d0f62eea18e2027f3b4449eaf06778",
    "macos_x64": "ef32b6949dc1ac7c0529f2703b7f81e046dab18783306a6bae25a4aee4d3fd67",
    "windows_x64": "7940416f594e7f1099885bb8aca6b7ed309e1b9875b08d339e9f264b5f0d5bb9",
}
