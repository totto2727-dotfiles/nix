{
  pkgs,
  defaultCacheUrl ? "http://127.0.0.1:18081",
  defaultUseAuthProxy ? false,
  withAuthProxyBin ? null,
}:

let
  inherit (pkgs) lib;

  pythonScript = pkgs.writeTextFile {
    name = "nix-cache-push.py";
    text = ''
      import argparse
      import json
      import os
      import re
      import subprocess
      import sys
      import urllib.parse

      STORE_DIR = "/nix/store"
      STORE_PREFIX = "/nix/store/"
      SKIPPED_SIGNATURE_PREFIX = "cache.nixos.org-1:"
      COMPRESSION_RE = re.compile(r"[A-Za-z0-9._-]+")
      POSITIVE_INT_RE = re.compile(r"[0-9]+")
      FORMAT2_KEYS = ("info", "storeDir", "version")
      PROXY_ENV_VARS = ("HTTPS_PROXY", "HTTP_PROXY", "https_proxy", "http_proxy")


      def fail(message, code=1):
          print(f"nix-cache-push: {message}", file=sys.stderr)
          raise SystemExit(code)


      def has_control_chars(value):
          return any(ord(ch) < 0x20 or ord(ch) == 0x7F for ch in value)


      def has_control_or_whitespace(value):
          return any(ch.isspace() or ord(ch) < 0x20 or ord(ch) == 0x7F for ch in value)


      def validate_compression(value):
          if not COMPRESSION_RE.fullmatch(value):
              fail(f"invalid --compression value: {value!r}", code=2)
          return value


      def validate_batch_size(value):
          if not POSITIVE_INT_RE.fullmatch(value):
              fail(f"invalid --batch-size value (must be a positive integer): {value!r}", code=2)
          parsed = int(value, 10)
          if parsed < 1:
              fail(f"invalid --batch-size value (must be a positive integer): {value!r}", code=2)
          return parsed


      def validate_and_prepare_url(raw_url, compression):
          if not raw_url:
              fail("destination URL must not be empty", code=2)
          if has_control_or_whitespace(raw_url):
              fail(f"destination URL must not contain whitespace or control characters: {raw_url!r}", code=2)
          if "#" in raw_url:
              fail(f"destination URL must not contain a fragment: {raw_url!r}", code=2)

          parsed = urllib.parse.urlsplit(raw_url)
          if parsed.fragment != "":
              fail(f"destination URL must not contain a fragment: {raw_url!r}", code=2)
          if parsed.username is not None or parsed.password is not None or "@" in parsed.netloc:
              fail(f"destination URL must not contain userinfo: {raw_url!r}", code=2)

          scheme = parsed.scheme.lower()
          if scheme not in ("http", "https", "file"):
              fail(f"unsupported destination URL scheme {scheme!r} (expected http, https, or file)", code=2)

          if scheme in ("http", "https"):
              if not parsed.hostname:
                  fail(f"destination URL must include a non-empty host: {raw_url!r}", code=2)
              try:
                  port = parsed.port
              except ValueError:
                  fail(f"destination URL has an invalid port: {raw_url!r}", code=2)
              if port is not None and not (1 <= port <= 65535):
                  fail(f"destination URL port out of range: {raw_url!r}", code=2)
          else:
              if not raw_url.lower().startswith("file://"):
                  fail(f"file destination URL must start with file://: {raw_url!r}", code=2)
              if parsed.netloc not in ("", "localhost"):
                  fail(f"file destination URL must not specify a remote host: {raw_url!r}", code=2)
              if not parsed.path.startswith("/") or len(parsed.path) <= 1:
                  fail(f"file destination URL must specify an absolute path: {raw_url!r}", code=2)

          query_pairs = urllib.parse.parse_qsl(parsed.query, keep_blank_values=True)
          has_compression = any(key == "compression" for key, _ in query_pairs)
          if has_compression:
              new_query = parsed.query
          elif parsed.query:
              if parsed.query.endswith("&"):
                  new_query = f"{parsed.query}compression={compression}"
              else:
                  new_query = f"{parsed.query}&compression={compression}"
          else:
              new_query = f"compression={compression}"

          dest_url = urllib.parse.urlunsplit((scheme, parsed.netloc, parsed.path, new_query, ""))
          return scheme, dest_url


      def is_existing_store_path(target):
          if not target.startswith(STORE_PREFIX):
              return False
          rest = target[len(STORE_PREFIX):]
          if not rest or rest.startswith("/"):
              return False
          if any(part == ".." for part in rest.split("/")):
              return False
          return os.path.lexists(target)


      def validate_store_path(path):
          if not isinstance(path, str) or not path.startswith(STORE_PREFIX):
              fail(f"invalid store path in nix path-info output: {path!r}")
          if has_control_or_whitespace(path):
              fail(f"invalid store path in nix path-info output: {path!r}")
          basename = path[len(STORE_PREFIX):]
          if not basename or "/" in basename or basename in (".", ".."):
              fail(f"invalid store path in nix path-info output: {path!r}")
          return path


      def extract_signatures(entry, path):
          if not isinstance(entry, dict):
              fail(f"invalid or missing path-info entry for {path}: {entry!r}")
          if "valid" in entry and entry["valid"] is not True:
              fail(f"store path reported as invalid: {path}")
          if "signatures" not in entry:
              return []
          sigs = entry["signatures"]
          if not isinstance(sigs, list) or not all(isinstance(sig, str) for sig in sigs):
              fail(f"invalid signatures field for {path}: {sigs!r}")
          return sigs


      def parse_path_info(raw_json):
          try:
              data = json.loads(raw_json)
          except json.JSONDecodeError as exc:
              fail(f"malformed JSON from nix path-info: {exc}")

          records = []
          if isinstance(data, list):
              for item in data:
                  if not isinstance(item, dict) or "path" not in item:
                      fail(f"invalid format 1 array entry from nix path-info: {item!r}")
                  path = validate_store_path(item["path"])
                  sigs = extract_signatures(item, path)
                  records.append((path, sigs))
          elif isinstance(data, dict):
              if any(key in data for key in FORMAT2_KEYS):
                  store_dir = data.get("storeDir")
                  if not isinstance(store_dir, str) or store_dir.rstrip("/") != STORE_DIR:
                      fail(f"unsupported or invalid storeDir in nix path-info output: {store_dir!r}")
                  info = data.get("info")
                  if not isinstance(info, dict):
                      fail(f"invalid info object in format 2 nix path-info output: {info!r}")
                  for basename, entry in info.items():
                      if (
                          not isinstance(basename, str)
                          or not basename
                          or "/" in basename
                          or basename in (".", "..")
                      ):
                          fail(f"invalid store path basename in nix path-info output: {basename!r}")
                      path = validate_store_path(f"{STORE_PREFIX}{basename}")
                      sigs = extract_signatures(entry, path)
                      records.append((path, sigs))
              else:
                  for path_key, entry in data.items():
                      path = validate_store_path(path_key)
                      sigs = extract_signatures(entry, path)
                      records.append((path, sigs))
          else:
              fail(f"unexpected JSON type from nix path-info: {type(data).__name__}")

          if not records:
              fail("nix path-info returned no store paths")

          by_path = {}
          for path, sigs in records:
              by_path.setdefault(path, set()).update(sigs)
          return by_path


      def run_command(cmd, **kwargs):
          try:
              return subprocess.run(cmd, **kwargs)
          except FileNotFoundError:
              fail(f"required executable not found: {cmd[0]}")


      def main():
          default_cache_url = os.environ.pop("_NIX_CACHE_PUSH_DEFAULT_URL", "")
          default_use_auth_proxy = os.environ.pop("_NIX_CACHE_PUSH_DEFAULT_USE_AUTH_PROXY", "0") == "1"
          with_auth_proxy_bin = os.environ.pop("_NIX_CACHE_PUSH_WITH_AUTH_PROXY_BIN", "") or None

          parser = argparse.ArgumentParser(
              prog="nix-cache-push",
              usage=(
                  "%(prog)s [--from <store-uri>] [--to <url>] [--compression <zstd|xz|none>] "
                  "[--batch-size <n>] [--no-build] [--dry-run] [-h|--help] [--] "
                  "<installable-or-store-path>..."
              ),
              description=(
                  "Upload runtime closure store paths to a Nix binary cache while skipping "
                  "paths signed by cache.nixos.org-1:. Destination defaults to "
                  "NIX_CACHE_PUSH_URL if set, otherwise the configured cache URL."
              ),
              allow_abbrev=False,
          )
          parser.add_argument(
              "--from",
              dest="from_store",
              default=None,
              metavar="<store-uri>",
              help="Source Nix store URI (for example ssh-ng://100.96.0.4).",
          )
          parser.add_argument(
              "--to",
              dest="to_url",
              default=None,
              metavar="<url>",
              help="Destination binary cache URL (http://, https://, or file://).",
          )
          parser.add_argument(
              "--compression",
              default="zstd",
              metavar="<zstd|xz|none>",
              help="Compression query parameter to append if absent (default: zstd).",
          )
          parser.add_argument(
              "--batch-size",
              default="200",
              type=str,
              metavar="<n>",
              help="Maximum store paths passed to each nix copy invocation (default: 200).",
          )
          parser.add_argument(
              "--no-build",
              action="store_true",
              help="Do not build non-existing local installables before querying path-info.",
          )
          parser.add_argument(
              "--dry-run",
              action="store_true",
              help="Print selected store paths to stdout without running nix copy.",
          )
          parser.add_argument(
              "targets",
              nargs="+",
              metavar="<installable-or-store-path>",
              help="Installables or /nix/store/... paths whose closures should be uploaded.",
          )
          args = parser.parse_args()

          for target in args.targets:
              if not target or has_control_chars(target):
                  fail(f"invalid target argument: {target!r}", code=2)

          if args.from_store is not None and (not args.from_store or has_control_chars(args.from_store)):
              fail(f"invalid --from value: {args.from_store!r}", code=2)

          compression = validate_compression(args.compression)
          batch_size = validate_batch_size(args.batch_size)

          if args.to_url is not None:
              raw_url = args.to_url
          elif os.environ.get("NIX_CACHE_PUSH_URL"):
              raw_url = os.environ["NIX_CACHE_PUSH_URL"]
          else:
              raw_url = default_cache_url

          scheme, dest_url = validate_and_prepare_url(raw_url, compression)

          if args.from_store is None and not args.no_build:
              build_targets = [target for target in args.targets if not is_existing_store_path(target)]
              if build_targets:
                  build_proc = run_command(
                      ["nix", "build", "--no-link", "--", *build_targets],
                      stdout=sys.stderr,
                  )
                  if build_proc.returncode != 0:
                      return build_proc.returncode

          path_info_cmd = ["nix", "path-info", "--recursive", "--json"]
          if args.from_store is not None:
              path_info_cmd.extend(["--store", args.from_store])
          path_info_cmd.extend(["--", *args.targets])

          info_proc = run_command(path_info_cmd, stdout=subprocess.PIPE, text=True)
          if info_proc.returncode != 0:
              fail(f"nix path-info failed with exit code {info_proc.returncode}", code=info_proc.returncode)

          by_path = parse_path_info(info_proc.stdout)
          all_paths = sorted(by_path.keys())
          upload_paths = [
              path
              for path in all_paths
              if not any(sig.startswith(SKIPPED_SIGNATURE_PREFIX) for sig in by_path[path])
          ]

          total_count = len(all_paths)
          upload_count = len(upload_paths)
          skipped_count = total_count - upload_count

          print(
              f"nix-cache-push: uploading {upload_count} of {total_count} closure store paths "
              f"({skipped_count} signed by {SKIPPED_SIGNATURE_PREFIX} skipped).",
              file=sys.stderr,
          )

          if args.dry_run:
              for path in upload_paths:
                  print(path)
              return 0

          if upload_count == 0:
              return 0

          has_proxy_env = any(bool(os.environ.get(var)) for var in PROXY_ENV_VARS)
          use_auth_proxy = (
              default_use_auth_proxy
              and with_auth_proxy_bin is not None
              and scheme == "https"
              and not has_proxy_env
          )

          for start in range(0, upload_count, batch_size):
              batch = upload_paths[start : start + batch_size]
              copy_cmd = ["nix", "copy", "--no-recursive"]
              if args.from_store is not None:
                  copy_cmd.extend(["--from", args.from_store])
              copy_cmd.extend(["--to", dest_url, "--", *batch])

              cmd = [with_auth_proxy_bin, "--no-git-sign", *copy_cmd] if use_auth_proxy else copy_cmd
              copy_proc = run_command(cmd)
              if copy_proc.returncode != 0:
                  return copy_proc.returncode

          return 0


      if __name__ == "__main__":
          raise SystemExit(main())
    '';
    checkPhase = ''
      ${pkgs.python3}/bin/python3 -B -c 'import ast, pathlib, sys; ast.parse(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))' "$target"
    '';
  };
in
pkgs.writeShellScriptBin "nix-cache-push" ''
  set -eu
  export _NIX_CACHE_PUSH_DEFAULT_URL=${lib.escapeShellArg defaultCacheUrl}
  export _NIX_CACHE_PUSH_DEFAULT_USE_AUTH_PROXY=${if defaultUseAuthProxy then "1" else "0"}
  export _NIX_CACHE_PUSH_WITH_AUTH_PROXY_BIN=${
    lib.escapeShellArg (lib.optionalString (withAuthProxyBin != null) "${withAuthProxyBin}")
  }
  exec ${pkgs.python3}/bin/python3 -B ${pythonScript} "$@"
''
