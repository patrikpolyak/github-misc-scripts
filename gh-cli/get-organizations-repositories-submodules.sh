#!/bin/bash

# gets the git submodules (from the .gitmodules file at HEAD) for all repositories in all organizations in an enterprise
# does not clone any repositories - reads .gitmodules through the GraphQL API
# useful for compiling a submodule dependency graph (e.g. for migration planning)

# need: `gh auth refresh -h github.com -s read:org -s read:enterprise`

# note: format is tsv with columns org, repo, submodule (the submodule url as written in .gitmodules)
#       a repository with multiple submodules results in multiple rows
#       only the root .gitmodules file at the default branch is checked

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
organizations=$(gh api graphql --paginate --hostname "$hostname" -f enterpriseName="$enterprise" -f query='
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
  echo -e "${RED}No organizations found for enterprise: $enterprise${NC}"
  echo -e "${RED}  - Check that you have the proper scopes for enterprise with 'gh auth status' - you need at least 'read:enterprise'${NC}"
  echo -e "${RED}  - You can run 'gh auth refresh -h github.com -s read:org -s read:enterprise' to add the scopes${NC}"
  echo -e "${RED}  - Or you can run 'gh auth login -h github.com' and authenticate using a PAT with the proper scopes${NC}"
  exit 1
fi

echo -e "Organization\tRepository\tSubmodule"

errors=""

# fetches one page of repositories; prints "PAGE<TAB>hasNextPage<TAB>endCursor" followed by one TSV row per submodule
fetch_page() {
  local org=$1 size=$2 cursor=$3
  local args=(-f orgName="$org" -F pageSize="$size")
  [ -n "$cursor" ] && args+=(-f cursor="$cursor")
  gh api graphql -H "X-Github-Next-Global-ID: 1" --hostname "$hostname" "${args[@]}" -f query='
    query getOrganizationRepositories($orgName: String!, $pageSize: Int!, $cursor: String) {
      organization(login: $orgName) {
        login
        repositories(first: $pageSize, after: $cursor) {
          nodes {
            name
            gitmodules: object(expression: "HEAD:.gitmodules") {
              ... on Blob {
                text
              }
            }
          }
          pageInfo {
            endCursor
            hasNextPage
          }
        }
      }
    }' --jq '.data.organization | .login as $org | .repositories | ["PAGE", .pageInfo.hasNextPage, .pageInfo.endCursor], (.nodes[] | select(.gitmodules.text != null) | .name as $repo | .gitmodules.text | split("\n")[] | select(test("^\\s*url\\s*=")) | sub("^\\s*url\\s*=\\s*"; "") | sub("\\s+$"; "") | [$org, $repo, .]) | @tsv' 2>&1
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
          nodes { name }
          pageInfo { endCursor hasNextPage }
        }
      }
    }' --jq '.data.organization.repositories | ["PAGE", .pageInfo.hasNextPage, .pageInfo.endCursor], (.nodes[] | [.name]) | @tsv' 2>&1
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
      result=$(echo "$result" | grep '^PAGE')
    fi

    echo "$result" | grep -v '^PAGE'
    count=$((count + 1))
    has_next=$(echo "$result" | grep '^PAGE' | cut -f2)
    cursor=$(echo "$result" | grep '^PAGE' | cut -f3)
    echo "  [$org] processed page $count" >&2
  done
done

if [ -n "$errors" ]; then
  echo -e "${RED}\nErrors encountered:\n$errors${NC}" >&2
fi
