#!/bin/bash

# Gets the IP allow list entries for all organizations in an enterprise
#
# Usage: ./get-organizations-ip-allow-list.sh <enterprise slug> [hostname] > output.tsv
#
# Requires a token with the `read:enterprise` and `admin:org` scopes:
#   gh auth refresh -h github.com -s read:enterprise,admin:org

if [ $# -lt 1 ]; then
  echo "Usage: $0 <enterprise slug> [hostname] > output.tsv"
  exit 1
fi

enterpriseslug=$1
hostname=${2:-"github.com"}
export PAGER=""

RED='\033[0;31m'
NC='\033[0m' # No Color

organizations=$(gh api graphql --hostname "$hostname" --paginate -H "X-Github-Next-Global-ID: 1" -f enterpriseName="$enterpriseslug" -f query='
query getEnterpriseOrganizations($enterpriseName: String! $endCursor: String) {
  enterprise(slug: $enterpriseName) {
    organizations(first: 100, after: $endCursor) {
      nodes {
        login
      }
      pageInfo {
        endCursor
        hasNextPage
      }
    }
  }
}' --jq '.data.enterprise.organizations.nodes[].login' 2>&1)

if [ $? -ne 0 ] || [ -z "$organizations" ] || [[ "$organizations" == *"INSUFFICIENT_SCOPES"* ]]; then
  echo -e "${RED}No organizations found for enterprise: $enterpriseslug${NC}" >&2
  echo -e "${RED}  - Check that you have the proper scopes with 'gh auth status' - you need 'read:enterprise' and 'admin:org'${NC}" >&2
  [ -n "$organizations" ] && echo -e "${RED}  - $organizations${NC}" >&2
  exit 1
fi

echo -e "Organization\tId\tAllow List Value\tName\tIs Active\tCreated At\tUpdated At"

errors=""

for org in $organizations; do
  output=$(gh api graphql --hostname "$hostname" --paginate -H "X-Github-Next-Global-ID: 1" -f organizationName="$org" -f query='
query getOrganizationIpAllowList($organizationName: String! $endCursor: String) {
  organization(login: $organizationName) {
    ipAllowListEntries(first: 100, after: $endCursor) {
      nodes {
        id
        allowListValue
        name
        isActive
        createdAt
        updatedAt
      }
      pageInfo {
        endCursor
        hasNextPage
      }
    }
  }
}' --jq ".data.organization.ipAllowListEntries.nodes[] | [\"$org\", .id, .allowListValue, .name, .isActive, .createdAt, .updatedAt] | @tsv" 2>&1)

  if [ $? -ne 0 ]; then
    errors="$errors\nError accessing organization: $org:\n$output"
  elif [ -n "$output" ]; then
    echo "$output"
  fi
done

if [ -n "$errors" ]; then
  echo -e "${RED}\nErrors encountered:\n$errors${NC}" >&2
fi
