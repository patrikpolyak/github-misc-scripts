#!/bin/bash

# gets the codeowner usage for all repositories in all organizations in an enterprise

# need: `gh auth refresh -h github.com -s read:org -s read:enterprise`

# note: format is tsv

if [ $# -lt 1 ]; then
    echo "usage: $0 <enterprise slug> <hostname> > output.tsv"
    exit 1
fi

enterprise=$1
hostname=${2:-"github.com"}
export PAGER=""

# Define color codes
RED='\033[0;31m'
NC='\033[0m' # No Color

# we can't do everything in a single call b/c we need to paginate orgs and then paginate repos in the next query (can't do double pagination with gh api)
organizations=$(gh api graphql --paginate --hostname $hostname -f enterpriseName="$enterprise" -f query='
query getEnterpriseOrganizations($enterpriseName: String! $endCursor: String) {
  enterprise(slug: $enterpriseName) {
    organizations(first: 100, after: $endCursor) {
      nodes {
        id
        login
      }
      pageInfo {
        endCursor
        hasNextPage
      }
    }
  }
}' --jq '.data.enterprise.organizations.nodes[].login')

# check to see if organizations is null - null error message is confusing otherwise
if [ -z "$organizations" ] || [[ "$organizations" == *"INSUFFICIENT_SCOPES"* ]]; then
  echo -e "${RED}No organizations found for enterprise: $enterpriseslug${NC}"
  echo -e "${RED}  - Check that you have the proper scopes for enterprise with 'gh auth status' - you need at least 'read:enterprise'${NC}"
  echo -e "${RED}  - You can run 'gh auth refresh -h github.com -s read:org -s read:enterprise' to add the scopes${NC}"
  echo -e "${RED}  - Or you can run 'gh auth login -h github.com' and authenticate using a PAT with the proper scopes${NC}"
  exit 1
fi

echo -e "Repository\tUses Codeowners"

errors=""

# fetches one page of repositories; prints "PAGE<TAB>hasNextPage<TAB>endCursor" followed by one TSV row per repository
fetch_page() {
  local org=$1 size=$2 cursor=$3
  local args=(-f orgName="$org" -F pageSize="$size")
  [ -n "$cursor" ] && args+=(-f cursor="$cursor")
  gh api graphql --hostname "$hostname" "${args[@]}" -f query='
    query getOrganizationRepositories($orgName: String!, $pageSize: Int!, $cursor: String) {
      organization(login: $orgName) {
        repositories(first: $pageSize, after: $cursor) {
          nodes {
            nameWithOwner
            root: object(expression: "HEAD:CODEOWNERS") {
              ... on Blob {
                byteSize
              }
            }
            github: object(expression: "HEAD:.github/CODEOWNERS") {
              ... on Blob {
                byteSize
              }
            }
            docs: object(expression: "HEAD:docs/CODEOWNERS") {
              ... on Blob {
                byteSize
              }
            }
          }
          pageInfo {
            endCursor
            hasNextPage
          }
        }
      }
    }' --jq '.data.organization.repositories | ["PAGE", .pageInfo.hasNextPage, .pageInfo.endCursor], (.nodes[] | [.nameWithOwner, (if .root.byteSize != null or .github.byteSize != null or .docs.byteSize != null then "TRUE" else "FALSE" end)]) | @tsv' 2>&1
}

# lightweight query (no file lookups) used to identify and skip a repository that keeps failing
fetch_name_only() {
  local org=$1 cursor=$2
  local args=(-f orgName="$org")
  [ -n "$cursor" ] && args+=(-f cursor="$cursor")
  gh api graphql --hostname "$hostname" "${args[@]}" -f query='
    query($orgName: String!, $cursor: String) {
      organization(login: $orgName) {
        repositories(first: 1, after: $cursor) {
          nodes { nameWithOwner }
          pageInfo { endCursor hasNextPage }
        }
      }
    }' --jq '.data.organization.repositories | ["PAGE", .pageInfo.hasNextPage, .pageInfo.endCursor], (.nodes[] | [.nameWithOwner, "ERROR"]) | @tsv' 2>&1
}

for org in $organizations
do
  cursor=""
  has_next="true"
  count=0
  while [ "$has_next" = "true" ]; do
    result=""
    status=1
    # back off on page size: 25 -> 5 -> 1, retrying each size once
    for size in 25 25 5 5 1 1; do
      result=$(fetch_page "$org" "$size" "$cursor")
      status=$?
      [ $status -eq 0 ] && break
      echo "  [$org] failed after $count repositories (page size $size, cursor '${cursor}'): $(echo "$result" | head -1)" >&2
      sleep 3
    done

    if [ $status -ne 0 ]; then
      # even a single repository fails: report it and skip over it
      result=$(fetch_name_only "$org" "$cursor")
      status=$?
      if [ $status -ne 0 ]; then
        errors="$errors\nError accessing organization: $org (after $count repositories, cursor '$cursor'):\n$result"
        break
      fi
      errors="$errors\nSkipped repository that failed to load: $(echo "$result" | grep -v '^PAGE' | cut -f1) (organization: $org)"
    fi

    echo "$result" | grep -v '^PAGE'
    count=$((count + $(echo "$result" | grep -vc '^PAGE')))
    has_next=$(echo "$result" | grep '^PAGE' | cut -f2)
    cursor=$(echo "$result" | grep '^PAGE' | cut -f3)
    echo "  [$org] processed $count repositories" >&2
  done
done

if [ -n "$errors" ]; then
  echo -e "${RED}\nErrors encountered:\n$errors${NC}"
fi
