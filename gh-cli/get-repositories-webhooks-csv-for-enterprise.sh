#!/bin/bash

# Gets a TSV list of repository webhooks for all organizations in an enterprise
# Output columns: organization, repository, is active, webhook url, secret (masked by the API)
#
# Usage: ./get-repositories-webhooks-csv-for-enterprise.sh <enterprise-slug> [hostname]
# Example: ./get-repositories-webhooks-csv-for-enterprise.sh my-enterprise > webhooks.tsv
#
# Requires: `gh auth refresh -h github.com -s read:org -s read:enterprise -s admin:repo_hook`
# (you must be an owner/admin of the organizations and repositories to read webhooks)

if [ $# -lt 1 ] || [ $# -gt 2 ] || [ -z "$1" ]; then
  echo "Usage: $(basename "$0") <enterprise-slug> [hostname]" >&2
  exit 1
fi

enterprise=$1
hostname=${2:-"github.com"}
export PAGER=""

orgs=$(gh api graphql --hostname "$hostname" --paginate -H "X-Github-Next-Global-ID: 1" -f enterpriseName="$enterprise" -f query='
query getEnterpriseOrganizations($enterpriseName: String!, $endCursor: String) {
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
}' --jq '.data.enterprise.organizations.nodes[].login')

if [ -z "$orgs" ]; then
  echo "No organizations found for enterprise: $enterprise" >&2
  echo "Check that the slug is correct and your token has the 'read:enterprise' and 'read:org' scopes" >&2
  exit 1
fi

echo -e "organization\trepository\tactive\turl\tsecret"

while read -r org; do
  echo "Processing organization: $org" >&2
  gh api "orgs/$org/repos" --hostname "$hostname" --paginate --jq '.[].name' | while read -r repo; do
    gh api "repos/$org/$repo/hooks" --hostname "$hostname" --paginate 2>/dev/null |
      jq -r --arg org "$org" --arg repo "$repo" '.[] | [$org, $repo, .active, .config.url, .config.secret] | @tsv'
  done
done <<< "$orgs"
