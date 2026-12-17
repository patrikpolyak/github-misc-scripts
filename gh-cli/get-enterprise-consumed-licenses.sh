#!/bin/bash

# gets the consumed licenses (users) for an enterprise and flattens them into one row per user
# columns match the "Download CSV report" on the enterprise's Billing and licensing > Licensing page

# note: the same report can also be downloaded manually from the portal:
#       Enterprise > Billing and licensing > Licensing > "Download CSV report"
#       use this script when you want to repeat/automate the export

# need: `gh auth refresh -h github.com -s read:enterprise`
# you need to be an enterprise owner or billing manager

# note: tsv is the default format
#       tsv/csv: one row per user, no data is dropped - list values (roles, emails, orgs with pending invites)
#                are joined with ";" and null values are empty
#       json:    the raw API response, a JSON array with one item per page (all fields)
#       csv output starts with a UTF-8 byte order mark so Excel displays non-ASCII names correctly

if [ $# -lt 1 ]
  then
    echo "usage: $0 <enterprise-slug> <hostname> <format: tsv|csv|json> > output.tsv"
    exit 1
fi

enterpriseslug=$1
hostname=${2:-"github.com"}
format=${3:-"tsv"}
export PAGER=""

# Define color codes
RED='\033[0;31m'
NC='\033[0m' # No Color

if [ "$format" != "tsv" ] && [ "$format" != "csv" ] && [ "$format" != "json" ]; then
  echo -e "${RED}Unknown format: $format - use tsv, csv, or json${NC}" >&2
  exit 1
fi

# --slurp wraps the pages in a JSON array - without it the pages are concatenated into invalid JSON
licenses=$(gh api --paginate --slurp --hostname $hostname "/enterprises/$enterpriseslug/consumed-licenses" 2>&1)

if [ $? -ne 0 ] || ! echo "$licenses" | jq -e 'type == "array" and (.[0] | has("users"))' > /dev/null 2>&1; then
  echo -e "${RED}Could not get the consumed licenses for enterprise: $enterpriseslug${NC}" >&2
  echo -e "${RED}  - Check that you are an enterprise owner or billing manager${NC}" >&2
  echo -e "${RED}  - Check your scopes with 'gh auth status' - you need at least 'read:enterprise'${NC}" >&2
  echo -e "${RED}  - You can run 'gh auth refresh -h $hostname -s read:enterprise' to add the scope${NC}" >&2
  echo -e "${RED}$licenses${NC}" >&2
  exit 1
fi

if [ "$format" == "json" ]; then
  echo "$licenses"
  exit 0
fi

header="GitHub com login\tGitHub com name\tEnterprise server user ids\tGitHub com user\tEnterprise server user\tVisual studio subscription user\tLicense type\tGitHub com profile\tGitHub com member roles\tGitHub com enterprise roles\tGitHub com verified domain emails\tGitHub com saml name\tGitHub com orgs with pending invites\tGitHub com two factor auth\tGitHub com two factor auth required by date\tGitHub com advanced security license user\tEnterprise server primary emails\tVisual studio license status\tVisual studio subscription email\tTotal user accounts"

# lists are joined with ";", null becomes empty, booleans/numbers become text
rows='def v: if type == "array" then join(";") elif . == null then "" else tostring end;
  .[].users[] | [
    .github_com_login, .github_com_name, .enterprise_server_user_ids, .github_com_user,
    .enterprise_server_user, .visual_studio_subscription_user, .license_type, .github_com_profile,
    .github_com_member_roles, .github_com_enterprise_roles, .github_com_verified_domain_emails,
    .github_com_saml_name_id, .github_com_orgs_with_pending_invites, .github_com_two_factor_auth,
    .github_com_two_factor_auth_required_by_date, .github_com_advanced_security_license_user,
    .enterprise_server_primary_emails, .visual_studio_license_status,
    .visual_studio_subscription_email, .total_user_accounts | v
  ]'

if [ "$format" == "tsv" ]; then
  echo -e "$header"
  echo "$licenses" | jq -r "$rows | @tsv"
else
  printf '\xEF\xBB\xBF'
  echo -e "$header" | tr '\t' ',' | sed 's/^/"/; s/,/","/g; s/$/"/'
  echo "$licenses" | jq -r "$rows | @csv"
fi
