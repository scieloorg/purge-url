#!/usr/bin/env bash

set -Eeuo pipefail

# -----------------------------------------------------------------------------
# Gera uma lista de URLs do SciELO para purge a partir de entradas no formato:
#
#   mr v29
#   sdeb v50n150
#   csp v42s1
#   ln n129
#
# O script consulta:
#   https://www.scielo.br/j/<acronimo>/grid
#
# e tenta localizar o identificador completo do fascículo, incluindo o ano.
#
# Compatível com Bash 3.x. Não usa arrays associativos.
# -----------------------------------------------------------------------------

BASE_URL="${BASE_URL:-https://www.scielo.br}"
INPUT_FILE="${1:-revistas-processadas.txt}"
OUTPUT_FILE="${2:-urls-purge.txt}"
ERROR_FILE="${3:-urls-purge-erros.log}"

USER_AGENT="${USER_AGENT:-Mozilla/5.0 SciELO-Cache-Purge-Resolver/3.0}"
CURL_CONNECT_TIMEOUT="${CURL_CONNECT_TIMEOUT:-15}"
CURL_MAX_TIME="${CURL_MAX_TIME:-60}"
ORIGIN_IP="${ORIGIN_IP:-}"

TMP_DIR="$(mktemp -d 2>/dev/null || mktemp -d -t scielo-purge)"
trap 'rm -rf "$TMP_DIR"' EXIT HUP INT TERM

: > "$OUTPUT_FILE"
: > "$ERROR_FILE"

log_error() {
    printf '%s\n' "$*" >> "$ERROR_FILE"
}

normalize_acronym() {
    printf '%s' "$1" \
        | tr '[:upper:]' '[:lower:]' \
        | tr -d '\r[:space:]'
}

normalize_issue() {
    printf '%s' "$1" \
        | tr '[:upper:]' '[:lower:]' \
        | tr -d '\r[:space:]'
}

validate_acronym() {
    local acronym="$1"
    [[ "$acronym" =~ ^[a-z0-9_-]+$ ]]
}

validate_issue() {
    local issue="$1"

    [[ "$issue" =~ ^v[0-9]+$ ]] && return 0
    [[ "$issue" =~ ^v[0-9]+n[0-9]+$ ]] && return 0
    [[ "$issue" =~ ^v[0-9]+s[0-9]+$ ]] && return 0
    [[ "$issue" =~ ^v[0-9]+nspe[0-9]+$ ]] && return 0
    [[ "$issue" =~ ^v[0-9]+suppl[0-9]+$ ]] && return 0
    [[ "$issue" =~ ^n[0-9]+$ ]] && return 0

    return 1
}

download_grid() {
    local acronym="$1"
    local output="$2"
    local url="${BASE_URL}/j/${acronym}/grid"

    if [[ -n "$ORIGIN_IP" ]]; then
        curl \
            --fail \
            --silent \
            --show-error \
            --location \
            --compressed \
            --connect-timeout "$CURL_CONNECT_TIMEOUT" \
            --max-time "$CURL_MAX_TIME" \
            --retry 3 \
            --retry-delay 2 \
            --user-agent "$USER_AGENT" \
            --header 'Accept: text/html,application/xhtml+xml' \
            --resolve "www.scielo.br:443:${ORIGIN_IP}" \
            --output "$output" \
            "$url"
    else
        curl \
            --fail \
            --silent \
            --show-error \
            --location \
            --compressed \
            --connect-timeout "$CURL_CONNECT_TIMEOUT" \
            --max-time "$CURL_MAX_TIME" \
            --retry 3 \
            --retry-delay 2 \
            --user-agent "$USER_AGENT" \
            --header 'Accept: text/html,application/xhtml+xml' \
            --output "$output" \
            "$url"
    fi
}

extract_issue_urls() {
    local html_file="$1"
    local acronym="$2"
    local requested="$3"

    python3 - "$html_file" "$acronym" "$requested" "$BASE_URL" <<'PY'
import html
import re
import sys
from html.parser import HTMLParser
from urllib.parse import urljoin, urlparse

html_file, acronym, requested, base_url = sys.argv[1:5]

class LinkParser(HTMLParser):
    def __init__(self):
        HTMLParser.__init__(self)
        self.hrefs = []

    def handle_starttag(self, tag, attrs):
        if tag.lower() != "a":
            return

        for name, value in attrs:
            if name.lower() == "href" and value:
                self.hrefs.append(html.unescape(value))


def requested_matches(requested_value, issue_part):
    requested_value = requested_value.lower()
    issue_part = issue_part.lower()

    if requested_value == issue_part:
        return True

    # Ex.: v42s1 pode corresponder a:
    # v42suppl1, v42nspe1 ou v42spe1
    match = re.fullmatch(r"v(\d+)s(\d+)", requested_value)
    if match:
        volume, supplement = match.groups()
        return issue_part in {
            "v{}suppl{}".format(volume, supplement),
            "v{}nspe{}".format(volume, supplement),
            "v{}spe{}".format(volume, supplement),
        }

    return False


with open(html_file, "r", encoding="utf-8", errors="replace") as fh:
    content = fh.read()

parser = LinkParser()
parser.feed(content)

# Captura URLs em href, scripts, JSON e atributos diversos.
pattern = re.compile(
    r"(?:https?://www\.scielo\.br)?"
    r"/j/{}/i/"
    r"[0-9]{{4}}\.[A-Za-z0-9]+".format(re.escape(acronym)),
    flags=re.IGNORECASE,
)

raw_candidates = pattern.findall(content)
candidates = list(parser.hrefs) + raw_candidates

path_pattern = re.compile(
    r"^/j/{}/i/(?P<identifier>[0-9]{{4}}\.[A-Za-z0-9]+)/?$".format(
        re.escape(acronym)
    ),
    flags=re.IGNORECASE,
)

matches = set()

for candidate in candidates:
    absolute = urljoin(base_url, candidate)
    parsed = urlparse(absolute)
    match = path_pattern.match(parsed.path)

    if not match:
        continue

    identifier = match.group("identifier").lower()

    try:
        _year, issue_part = identifier.split(".", 1)
    except ValueError:
        continue

    if requested_matches(requested, issue_part):
        matches.add(
            "{}/j/{}/i/{}/".format(
                base_url.rstrip("/"),
                acronym,
                identifier,
            )
        )

for value in sorted(matches):
    print(value)
PY
}

add_purge_urls() {
    local acronym="$1"
    local issue_url="$2"

    printf '%s\n' \
        "${BASE_URL}/j/${acronym}/" \
        "${BASE_URL}/j/${acronym}/grid" \
        "$issue_url" \
        "${issue_url}?ilang=pt_BR" \
        "${issue_url}?ilang=en" \
        "${issue_url}?ilang=es" \
        >> "$OUTPUT_FILE"
}

if [[ ! -r "$INPUT_FILE" ]]; then
    printf 'Erro: arquivo de entrada não encontrado ou sem permissão de leitura: %s\n' \
        "$INPUT_FILE" >&2
    exit 1
fi

if ! command -v curl >/dev/null 2>&1; then
    printf 'Erro: curl não está instalado.\n' >&2
    exit 1
fi

if ! command -v python3 >/dev/null 2>&1; then
    printf 'Erro: python3 não está instalado.\n' >&2
    exit 1
fi

line_number=0

while IFS= read -r line || [[ -n "$line" ]]; do
    line_number=$((line_number + 1))

    # Remove CR de arquivos Windows.
    line="$(printf '%s' "$line" | tr -d '\r')"

    # Ignora linhas vazias ou comentários.
    [[ -z "${line//[[:space:]]/}" ]] && continue
    [[ "$line" =~ ^[[:space:]]*# ]] && continue

    # Divide somente em três campos para detectar conteúdo extra.
    set -- $line
    raw_acronym="${1:-}"
    raw_issue="${2:-}"
    extra="${3:-}"

    if [[ -z "$raw_acronym" || -z "$raw_issue" || -n "$extra" ]]; then
        log_error "Linha ${line_number} inválida: esperado \"<acronimo> <volume-numero>\""
        continue
    fi

    acronym="$(normalize_acronym "$raw_acronym")"
    requested="$(normalize_issue "$raw_issue")"

    if ! validate_acronym "$acronym"; then
        log_error "Linha ${line_number}: acrônimo inválido: ${raw_acronym}"
        continue
    fi

    if ! validate_issue "$requested"; then
        log_error "Linha ${line_number}: volume/número inválido para ${acronym}: ${raw_issue}"
        continue
    fi

    html_file="${TMP_DIR}/${acronym}.html"
    status_file="${TMP_DIR}/${acronym}.status"
    matches_file="${TMP_DIR}/${acronym}-${requested}.txt"

    printf 'Consultando %-14s %s\n' "$acronym" "$requested"

    # Faz um único download por revista.
    if [[ ! -f "$status_file" ]]; then
        if download_grid "$acronym" "$html_file"; then
            printf 'ok\n' > "$status_file"
        else
            printf 'error\n' > "$status_file"
            log_error "${acronym} ${requested}: falha ao acessar ${BASE_URL}/j/${acronym}/grid"
            continue
        fi
    fi

    cache_status="$(cat "$status_file")"

    if [[ "$cache_status" != "ok" ]]; then
        log_error "${acronym} ${requested}: grade da revista indisponível"
        continue
    fi

    if ! extract_issue_urls \
        "$html_file" \
        "$acronym" \
        "$requested" \
        > "$matches_file"; then
        log_error "${acronym} ${requested}: erro ao interpretar a página da revista"
        continue
    fi

    match_count="$(awk 'NF' "$matches_file" | sort -u | wc -l | tr -d ' ')"

    case "$match_count" in
        0)
            log_error "${acronym} ${requested}: fascículo não encontrado na página da revista"
            ;;

        1)
            issue_url="$(awk 'NF' "$matches_file" | sort -u | head -n 1)"
            printf '  Encontrado: %s\n' "$issue_url"
            add_purge_urls "$acronym" "$issue_url"
            ;;

        *)
            log_error "${acronym} ${requested}: correspondência ambígua; encontradas ${match_count} URLs:"
            sort -u "$matches_file" | sed 's/^/  /' >> "$ERROR_FILE"
            ;;
    esac

done < "$INPUT_FILE"

sort -u "$OUTPUT_FILE" -o "$OUTPUT_FILE"

url_count="$(awk 'NF' "$OUTPUT_FILE" | wc -l | tr -d ' ')"
error_count="$(awk 'NF' "$ERROR_FILE" | wc -l | tr -d ' ')"

printf '\nURLs geradas: %s\n' "$url_count"
printf 'Arquivo de saída: %s\n' "$OUTPUT_FILE"
printf 'Linhas de erro/aviso: %s\n' "$error_count"

if [[ -s "$ERROR_FILE" ]]; then
    printf 'Arquivo de erros: %s\n' "$ERROR_FILE"
fi
