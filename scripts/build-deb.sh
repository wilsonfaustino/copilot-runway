#!/bin/bash
# Build the Debian package of the runway command in dist/, for the architecture of this machine.
# Run it on Debian 12 with Swift 6.4, libsqlite3-dev and dpkg-dev, or in the container that
# .github/workflows/deb.yml uses. The package then installs on Debian 12 and later.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

version="$(sed -n 's/^[[:space:]]*"MARKETING_VERSION": "\([^"]*\)",$/\1/p' CopilotRunway.xcodeproj/project.xcproj | sort -u)"
if [[ -z "$version" || "$version" == *$'\n'* ]]; then
  echo "error: expected one MARKETING_VERSION in CopilotRunway.xcodeproj/project.xcproj" >&2
  exit 1
fi
architecture="$(dpkg --print-architecture)"

build_dir="$repo_root/dist/deb-build"
build_options=(-c release --product runway --static-swift-stdlib --scratch-path "$build_dir")
swift build "${build_options[@]}"
binary_path="$(swift build "${build_options[@]}" --show-bin-path)/runway"

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
package_root="$work_dir/package"
install -D -m 755 "$binary_path" "$package_root/usr/bin/runway"
strip "$package_root/usr/bin/runway"

# The binary contains the Swift runtime, ICU 76.1 (from Foundation), swift-crypto and swift-asn1.
# Their licenses require a copy.
copyright_path="$package_root/usr/share/doc/copilot-runway/copyright"
install -D -m 644 LICENSE "$copyright_path"
for license_path in \
  "$build_dir"/checkouts/swift-{crypto,asn1}/{LICENSE,NOTICE}.txt \
  /usr/share/swift/LICENSE.txt Linux/ICU-LICENSE.txt; do
  printf '\n==== %s ====\n\n' "${license_path#"$build_dir/checkouts/"}" >> "$copyright_path"
  cat "$license_path" >> "$copyright_path"
done

# dpkg-shlibdeps finds the packages of the shared libraries. It stops without a debian/control file.
mkdir "$work_dir/debian" "$package_root/DEBIAN"
touch "$work_dir/debian/control"
library_packages="$(cd "$work_dir" && dpkg-shlibdeps -O package/usr/bin/runway | sed -n 's/^shlibs:Depends=//p')"
if [[ -z "$library_packages" ]]; then
  echo "error: dpkg-shlibdeps found no library packages" >&2
  exit 1
fi

cat > "$package_root/DEBIAN/control" <<CONTROL
Package: copilot-runway
Version: $version
Architecture: $architecture
Maintainer: Wilson Faustino <wilsonfaustino@users.noreply.github.com>
Depends: $library_packages, ca-certificates
Recommends: gh
Section: utils
Priority: optional
Homepage: https://github.com/wilsonfaustino/copilot-runway
Description: GitHub Copilot credit runway in the terminal
 Shows how many GitHub Copilot AI credits are left, how fast they burn,
 the projected run-out date, and the top models and kinds of work.
CONTROL

package_path="dist/copilot-runway_${version}_${architecture}.deb"
dpkg-deb --build --root-owner-group "$package_root" "$package_path"
echo "built: $package_path"
