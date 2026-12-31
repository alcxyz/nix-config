# Body of the gt command (default.nix), which binds tea_url and tea_ssh_host
# before it. It answers the calls T3 Code makes to Gitea's gt 2, for one
# instance and with the activated API token, and refuses everything else.
fail() {
  echo "gt: $2" >&2
  exit "$1"
}

check_host() {
  [[ $1 == "$tea_url" ]] || fail 1 "only $tea_url is configured, not $1"
}

# The token goes to curl through a file descriptor, never as an argument.
# Prints the response body, and on standard error the status line and the two
# headers T3 reads for paging. Returns 3 when no server answered. Following a
# redirect to another host, curl leaves the token out.
request() {
  local method=$1 url=$2 body=$3 report line status=000 link='' total='' errors=''
  # --disable comes first and skips ~/.curlrc, where tracing could be on.
  local options=(--disable --silent --show-error --max-time 60 --request "$method" --header 'Accept: application/json')
  [[ $method != GET ]] || options+=(--location --max-redirs 5)
  [[ -z $body ]] || options+=(--header 'Content-Type: application/json' --data-binary @-)
  { report=$(curl "${options[@]}" --header @<(printf 'Authorization: token %s\n' "$token") \
    --write-out '%{stderr}\nstatus:%{http_code}\nlink:%header{link}\ntotal:%header{x-total-count}\n' \
    -- "$url" 2>&1 >&3 3>&-) || true; } 3>&1
  while IFS= read -r line; do
    case $line in
      status:*) status=${line#status:} ;;
      link:*) link=${line#link:} ;;
      total:*) total=${line#total:} ;;
      ?*) errors+=$line$'\n' ;;
    esac
  done <<<"$report"
  printf '%s' "$errors" >&2
  [[ $status != 000 ]] || return 3
  printf 'HTTP/1.1 %s\n' "$status" >&2
  [[ -z $link ]] || printf 'link: %s\n' "$link" >&2
  [[ -z $total ]] || printf 'x-total-count: %s\n' "$total" >&2
  [[ $status == 2?? && -z $errors ]]
}

[[ "${1-}" != version ]] || {
  echo "gt 2 for T3 Code ($tea_url)"
  exit 0
}

token_file=${FORGEJO_API_TOKEN_FILE:-}
token=
if [[ -n $token_file ]]; then
  if [[ -f $token_file && -r $token_file ]]; then
    token=$(<"$token_file")
  fi
  [[ -n ${token//[[:space:]]/} ]] || fail 1 "no token in $token_file (missing, unreadable or empty)"
fi

case "${1-} ${2-}" in
  "auth status")
    verify=
    for argument in "${@:3}"; do
      [[ $argument != --verify ]] || verify=1
    done
    if [[ -z $token ]]; then
      echo '[]'
    elif [[ -z $verify ]]; then
      # The token does not say whose it is, so repositories need their owner.
      jq -n --arg host "$tea_url" '[{host: $host, user: "", active: true}]'
    else
      status=0
      account=$(request GET "$tea_url/api/v1/user" '' 2>/dev/null) || status=$?
      case $status in
        0) jq --arg host "$tea_url" '[{host: $host, user: .login, active: true, verified: true}]' <<<"$account" ;;
        3) jq -n --arg host "$tea_url" '[{host: $host, user: "", active: true, verified: false, error: "cannot reach the server"}]' ;;
        *) jq -n --arg host "$tea_url" '[{host: $host, user: "", active: true, verified: false, error: "the server refused the token"}]' ;;
      esac
    fi
    ;;
  "config get")
    [[ ${4-} != --host ]] || check_host "${5-}"
    case ${3-} in
      ssh_host) echo "$tea_ssh_host" ;;
      default_host) echo "$tea_url" ;;
      *) fail 1 "unknown setting ${3-}" ;;
    esac
    ;;
  api\ *)
    shift
    method=GET input='' url=''
    while (($#)); do
      case $1 in
        --include) shift ;;
        --host)
          check_host "$2"
          shift 2
          ;;
        --method)
          method=$2
          shift 2
          ;;
        --input)
          [[ $2 == - ]] || fail 2 "only --input - is supported"
          input=1
          shift 2
          ;;
        -*) fail 2 "unsupported option $1" ;;
        *)
          url=$1
          shift
          ;;
      esac
    done
    [[ $url == "$tea_url"/api/v1/* ]] || fail 2 "only $tea_url/api/v1/ is supported"
    [[ -n $token ]] || fail 4 "FORGEJO_API_TOKEN_FILE is not set"
    request "$method" "$url" "$input"
    ;;
  *) fail 2 "only T3 Code's calls are supported: version, auth status, config get, api" ;;
esac
