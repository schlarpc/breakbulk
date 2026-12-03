# The MSVC CRT and Windows SDK the msvc checks use (msvc-sdk in
# ./default.nix, the msvc fixtures in ./fixtures.nix), pinned to one
# channel manifest so a rebuild downloads the same packages.
{ breakbulk, xwinPkgs }:
breakbulk.xwinSdk {
  pkgs = xwinPkgs;
  channelManifest = xwinPkgs.fetchurl {
    url = "https://download.visualstudio.microsoft.com/download/pr/95995f57-8355-4ff5-8d90-a7e1669fb3b3/a788dfa3e6f50a33f7dee8396fd40d2946c69a776c0cfa5208f56d461fd1a825/VisualStudio.17.Release.chman";
    hash = "sha256-RKPn3ERIbJRavcH66X5+It5NBegPA7AOkwK6S3LD4OM=";
  };
  crt = "14.44.17.14";
  sdk = "10.0.26100";
  arches = [
    "x86_64"
    "aarch64"
  ];
  hash = "sha256-F8eds1mCWRdoqwUSb8ykAe8M7mMuOhihv3xr8+Vmhyw=";
}
