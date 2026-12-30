#!/bin/sh
# All Debian tools and libraries come from the locked build dependency set.
set -eu
mkdir /build
cd /build
dpkg-source -x /inputs/*.dsc openssh
cd openssh
# The source hashes were checked against Debian's signed Sources index.
# Only omit the desktop askpass application and installer udebs.
export DEB_BUILD_PROFILES="pkg.openssh.nognome noudeb"
export DEB_BUILD_OPTIONS="parallel=2"
echo "Starting Debian rules for $(dpkg-parsechangelog -SVersion)"
dpkg-buildpackage -B -us -uc -j2 > /tmp/rules.log 2>&1 ||
    { tail -120 /tmp/rules.log; exit 1; }
for phase in 'debian/build-deb unit compat-tests' 'debian/keygen-test$' 'debian/check-ucf-md5sums'; do
    grep -E "$phase" /tmp/rules.log || { echo "Missing Debian test phase $phase" >&2; exit 1; }
done
cp ../openssh-server_*_amd64.deb /persist/result
