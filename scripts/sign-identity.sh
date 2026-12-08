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
#       or that name. Exits 1 when there is none, 2 when several share the name, and 3 when the only ones there have
#       expired, been revoked or are not valid yet, so cannot sign.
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

# What `security find-identity` prints for one that codesign would refuse after a whole build.
unusable='CSSMERR_TP_CERT_(EXPIRED|REVOKED|NOT_VALID_YET)'

# "<SHA-1> <name>" for each identity in a `security find-identity` listing. One that is valid is listed twice, and
# counts once.
identities() {
  sed -n 's/^ *[0-9]*) \([0-9A-F]\{40\}\) "\(.*\)".*$/\1 \2/p' <<< "$1" | sort -u
}

# The SHA-1s of the identities in $1 that are $2: by their SHA-1, or by their whole name.
matching() {
  if [[ "$2" =~ ^[0-9A-Fa-f]{40}$ ]]; then
    awk -v sha="$(tr 'a-f' 'A-F' <<< "$2")" '$1 == sha { print $1 }' <<< "$1"
  else
    awk -v name="$2" 'substr($0, 42) == name { print $1 }' <<< "$1"
  fi
}

resolve() {
  local wanted="$1" listing matches count
  # An identity is a certificate with its private key; a certificate alone cannot sign. A self-signed one is listed
  # as not trusted, which is fine for running on this Mac, so the "valid only" filter is not used.
  listing="$(security find-identity -p codesigning 2>/dev/null || true)"
  matches="$(matching "$(identities "$(grep -v -E "$unusable" <<< "$listing" || true)")" "$wanted")"
  count="$(grep -c . <<< "$matches" || true)"
  case "$count" in
    0)
      # One that is there but cannot sign is told apart: it is not missing, and the fix is another certificate.
      # Keychain Access makes a self-signed certificate valid for a year.
      if [ -n "$(matching "$(identities "$(grep -E "$unusable" <<< "$listing" || true)")" "$wanted")" ]; then
        return 3
      fi
      return 1
      ;;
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
