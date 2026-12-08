#!/bin/bash
# Which certificate signs Niche. macOS ties the permissions a person has allowed (Calendar, Automation, folders) to the
# certificate a copy is signed with, not to the certificate's name: two can share a name, and one made again under the
# old name is another certificate. So a certificate is always named by its SHA-1, which only it has. Used by bundle.sh,
# and by update.sh to sign a new copy with the very certificate the installed one is signed with.
#   scripts/sign-identity.sh leaf <Niche.app>
#       Prints the SHA-1 of the certificate the app is signed with. Prints nothing for a copy signed ad-hoc or not
#       signed, which has no certificate. Fails when the copy is signed with one that could not be read.
#   scripts/sign-identity.sh resolve <SHA-1 or name>
#       Prints the SHA-1 of the one identity in the keychain (a certificate with its private key) that has that SHA-1
#       or that name. Exits 1 when there is none, and 2 when several share the name.
set -euo pipefail

leaf() (
  local app="$1" info dir
  if ! info="$(codesign -dvv "$app" 2>&1)"; then
    case "$info" in
      *"not signed at all"*) return 0 ;;
    esac
    echo "error: the signature of $app could not be read." >&2
    return 1
  fi
  # Said by the signature itself: a certificate that merely failed to come out below is never taken for ad-hoc.
  if grep -q '^Signature=adhoc$' <<< "$info"; then return 0; fi
  dir="$(mktemp -d)"
  trap 'rm -rf "$dir"' EXIT
  # Written as <prefix>0, <prefix>1, …: the certificate that signed first, then those that vouch for it.
  codesign -d --extract-certificates="$dir/certificate" "$app" > /dev/null 2>&1 || true
  if [ ! -s "$dir/certificate0" ]; then
    echo "error: the certificate $app is signed with could not be read." >&2
    return 1
  fi
  shasum -a 1 "$dir/certificate0" | cut -c 1-40 | tr 'a-f' 'A-F'
)

resolve() {
  local wanted="$1" identities matches count
  # "<SHA-1> <name>" for each. An identity is a certificate with its private key; a certificate alone cannot sign. A
  # self-signed one is listed as not trusted, which is fine for running on this Mac, so the "valid only" filter is not
  # used; one that has expired, been revoked or is not valid yet is left out, as codesign would refuse it after a whole
  # build. One that is valid is listed twice, and counts once.
  identities="$(security find-identity -p codesigning 2>/dev/null \
    | grep -v -E 'CSSMERR_TP_CERT_(EXPIRED|REVOKED|NOT_VALID_YET)' \
    | sed -n 's/^ *[0-9]*) \([0-9A-F]\{40\}\) "\(.*\)".*$/\1 \2/p' | sort -u)"
  if [[ "$wanted" =~ ^[0-9A-Fa-f]{40}$ ]]; then
    wanted="$(tr 'a-f' 'A-F' <<< "$wanted")"
    matches="$(awk -v sha="$wanted" '$1 == sha { print $1 }' <<< "$identities")"
  else
    matches="$(awk -v name="$wanted" 'substr($0, 42) == name { print $1 }' <<< "$identities")"
  fi
  count="$(grep -c . <<< "$matches" || true)"
  case "$count" in
    0) return 1 ;;
    1) echo "$matches" ;;
    *)
      echo "error: $count certificates in the keychain are named '$wanted':" >&2
      sed 's/^/         /' <<< "$matches" >&2
      echo "       Set NICHE_SIGN_IDENTITY to the SHA-1 of the one to sign with." >&2
      return 2
      ;;
  esac
}

case "${1:-}" in
  leaf) [ $# -eq 2 ] || { echo "usage: $0 leaf <Niche.app>" >&2; exit 64; }; leaf "$2" ;;
  resolve) [ $# -eq 2 ] || { echo "usage: $0 resolve <SHA-1 or name>" >&2; exit 64; }; resolve "$2" ;;
  *) echo "usage: $0 leaf <Niche.app> | resolve <SHA-1 or name>" >&2; exit 64 ;;
esac
