#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

cd -- "$(dirname -- "$0")/.."
# shellcheck source=/dev/null
source /etc/os-release
if [[ ${VERSION_CODENAME:-} != trixie || $(uname -m) != armv6l || $(dpkg --print-architecture) != armhf ]]; then
    echo 'Build inside a 32-bit Raspberry Pi OS Trixie ARMv6 environment.' >&2
    exit 1
fi

source_dir=$PWD
work_dir=$(mktemp -d)
trap 'rm -r -- "$work_dir"' EXIT
build_dir=$work_dir/build
package_dir=$work_dir/package
artifact_dir=$source_dir/packages-armv6
revision=$(git rev-parse HEAD)
if tag=$(git describe --tags --exact-match 2>/dev/null) && [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    version=${tag#v}
else
    commit_time=$(git show -s --format=%ct HEAD)
    version=0~git$(date -u -d "@$commit_time" +%Y%m%d%H%M%S).${revision:0:12}
fi

cmake -S . -B "$build_dir" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_FLAGS='-march=armv6zk -mfpu=vfp -mfloat-abi=hard' \
    -DMANPAGES=OFF -DVCLIENT=ON -DVSIM=ON -DBUILD_TESTING=ON
cmake --build "$build_dir" --parallel 2
ctest --test-dir "$build_dir" --output-on-failure

install -Dm755 "$build_dir/vcontrold" "$package_dir/usr/sbin/vcontrold"
install -Dm755 "$build_dir/vclient" "$package_dir/usr/bin/vclient"
install -Dm644 COPYING "$package_dir/usr/share/doc/vcontrold/copyright"
printf '%s\n' "https://github.com/anzimber/vcontrold/commit/$revision" \
    > "$package_dir/usr/share/doc/vcontrold/build-revision"

for binary in "$package_dir/usr/sbin/vcontrold" "$package_dir/usr/bin/vclient"; do
    attributes=$(readelf -A "$binary")
    if ! grep -Eq 'Tag_CPU_arch: v6([A-Za-z]*)$' <<< "$attributes"; then
        echo "Expected ARMv6 metadata in $binary" >&2
        exit 1
    fi
done

mkdir -p "$work_dir/debian" "$package_dir/DEBIAN" "$artifact_dir"
cat > "$work_dir/debian/control" <<'CONTROL'
Source: vcontrold
Section: utils
Priority: optional
Maintainer: anzimber <anzimber@users.noreply.github.com>

Package: vcontrold
Architecture: armhf
Description: Viessmann Optolink daemon and command-line client
CONTROL
shlibs=$(cd "$work_dir" && dpkg-shlibdeps -O -e "$package_dir/usr/sbin/vcontrold" -e "$package_dir/usr/bin/vclient")
if [[ $shlibs != shlibs:Depends=* ]]; then
    echo "Cannot determine package dependencies: $shlibs" >&2
    exit 1
fi

cat > "$package_dir/DEBIAN/control" <<CONTROL
Package: vcontrold
Version: $version
Architecture: armhf
Section: utils
Priority: optional
Maintainer: anzimber <anzimber@users.noreply.github.com>
Depends: ${shlibs#shlibs:Depends=}
Homepage: https://github.com/anzimber/vcontrold
Description: Viessmann Optolink daemon and command-line client
 Built for Raspberry Pi OS Trixie and the original Raspberry Pi and Pi Zero.
CONTROL
package=vcontrold_${version}_raspios-trixie-armv6_armhf.deb
dpkg-deb --root-owner-group --build "$package_dir" "$artifact_dir/$package"
(cd "$artifact_dir" && sha256sum "$package" > "$package.sha256")
