Name:           openooda
Version:        2.15.0
Release:        1%{?dist}
Summary:        openOODA — Primary Systems Language for the AI Era
License:        Apache-2.0
URL:            https://openooda.org
Source0:        https://github.com/openOODA/install/archive/v%{version}.tar.gz
Source1:        profile.d.sh
ExclusiveArch:  x86_64 aarch64

%description
openOODA — Primary Systems Language for the AI Era.

The openOODA toolchain: driver, compiler, runtime, standard library,
package manager, language server, MCP server, and terminal UI.

%install
mkdir -p %{buildroot}/usr/bin
mkdir -p %{buildroot}/usr/lib/openooda
mkdir -p %{buildroot}/etc/profile.d
for f in %{_sourcedir}/../dist/*-linux-* %{_sourcedir}/../dist/*.a; do
  [ -f "$f" ] || continue
  case "$f" in
    *.tar.gz|*.sig) continue ;;
    *.a)
      install -m 0644 "$f" "%{buildroot}/usr/lib/openooda/$(basename "$f")" ;;
    *)
      b=$(basename "$f" | sed -E 's/-linux-(x86_64|arm64)$//')
      install -m 0755 "$f" "%{buildroot}/usr/bin/$b" ;;
  esac
done
if [ ! -d "%{_sourcedir}/../dist/ooda-standard" ]; then
  echo "missing pre-verified dist/ooda-standard" >&2
  exit 1
fi
cp -a "%{_sourcedir}/../dist/ooda-standard" %{buildroot}/usr/lib/openooda/ooda-standard
install -m 0644 %{_sourcedir}/profile.d.sh %{buildroot}/etc/profile.d/openooda.sh

%files
/usr/bin/*
/usr/lib/openooda/*
/etc/profile.d/openooda.sh

%changelog
* Sun Dec 27 2026 openOODA Authors <ops@openooda.org> - 2.15.0-1
- Sync packaging with VERSION 2.15.0; harden tar/prefix/curl/minisign, skip .tar.gz/.sig in /usr/bin, set OODA_RUNTIME_ROOT
* Tue Dec 15 2026 openOODA Authors <ops@openooda.org> - 2.13.4-1
- Sync packaging with VERSION 2.13.4; pin hub release URLs instead of latest
* Mon Dec 14 2026 openOODA Authors <ops@openooda.org> - 2.13.3-1
- Sync packaging with VERSION 2.13.3; fix clean-room ins_mkdir_p parent-prefix handling
* Mon Dec 14 2026 openOODA Authors <ops@openooda.org> - 2.13.2-1
- Sync packaging with VERSION 2.13.2; fail closed in publish_hub when HOME is unset/empty
* Mon Dec 14 2026 openOODA Authors <ops@openooda.org> - 2.13.1-1
- Sync packaging with VERSION 2.13.1; remove glibc dep, unpinned git clone, and .a clobber
* Sat Nov 21 2026 openOODA Authors <ops@openooda.org> - 2.5.0-1
- Sync packaging with VERSION 2.5.0; cut over ooda-player -> ooda-media v0.6.1 and bump ooda-camera v0.6.0 (72 pkgs)
* Sat Nov 21 2026 openOODA Authors <ops@openooda.org> - 2.4.0-1
- Sync packaging with VERSION 2.4.0; ship ooda-calendar v0.1.0, ooda-flasher v0.5.0, ooda-screenshot v0.1.0 (72 pkgs)
* Sat Nov 21 2026 openOODA Authors <ops@openooda.org> - 2.3.0-1
- Sync packaging with VERSION 2.3.0; ship ooda-clock v0.1.0, ooda-calculator v0.3.0, ooda-passwords v0.5.0, and ooda-voxel v0.2.1 feedback (70 pkgs)
* Sat Nov 21 2026 openOODA Authors <ops@openooda.org> - 2.2.0-1
- Sync packaging with VERSION 2.2.0; retire ooda-audio, rename ooda-store -> ooda-software v0.9.0, bump ooda-photos v0.7.0 (69 pkgs)
* Tue Nov 17 2026 openOODA Authors <ops@openooda.org> - 2.0.0-1
- Sync packaging with VERSION 2.0.0; canonical ooda-<word> cutover (oodac -> ooda-compiler, oostd -> ooda-standard)
* Sun Nov 15 2026 openOODA Authors <ops@openooda.org> - 0.2.9-1
- Sync packaging with VERSION 0.2.9
* Sun Nov 15 2026 openOODA Authors <ops@openooda.org> - 0.2.8-1
- Sync packaging with VERSION 0.2.8
* Sun Nov 15 2026 openOODA Authors <ops@openooda.org> - 0.2.7-1
- Sync packaging with VERSION 0.2.7
* Fri Nov 06 2026 openOODA Authors <ops@openooda.org> - 0.2.6-1
- Sync packaging with VERSION 0.2.6; umbrella-release assets; license corrected to Apache-2.0
* Thu Sep 10 2026 openOODA Authors <ops@openooda.org> - 0.1.30-1
- Sync packaging with VERSION 0.1.30, add blackbox, strip arch suffixes
* Thu Sep 03 2026 openOODA Authors <ops@openooda.org> - 0.1.0-1
- Initial RPM package
