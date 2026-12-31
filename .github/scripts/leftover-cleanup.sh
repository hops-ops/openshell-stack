#!/usr/bin/env bash
# Delete leftover e2e-osh-<digits> clusters and their nodes.
# Skip a cluster when its github-run-id tag belongs to another workflow run
# that is still in progress. The current run is already finished, so its
# cluster is deleted even though this workflow is still running.
set -euo pipefail

leftover_clusters() {
  local listed
  if ! listed=$(aws eks list-clusters --query 'clusters' --output text); then
    echo "Failed to list EKS clusters" >&2
    return 1
  fi
  printf '%s\n' "$listed" | tr '\t' '\n' | awk '/^e2e-osh-[0-9]+$/'
}

in_progress_runs() {
  local page=1
  local ids=""
  while true; do
    local body
    if ! body=$(curl -fsSL \
      -H "Authorization: Bearer ${GITHUB_TOKEN}" \
      -H "Accept: application/vnd.github+json" \
      -H "X-GitHub-Api-Version: 2022-11-28" \
      "https://api.github.com/repos/${GITHUB_REPOSITORY}/actions/runs?status=in_progress&per_page=100&page=${page}"); then
      echo "Failed to list in-progress workflow runs" >&2
      return 1
    fi
    local page_ids
    if ! page_ids=$(printf '%s' "$body" | jq -r '.workflow_runs[].id'); then
      echo "Failed to parse in-progress workflow runs" >&2
      return 1
    fi
    if [ -z "$page_ids" ]; then
      break
    fi
    ids="${ids}${ids:+$'\n'}${page_ids}"
    local count
    count=$(printf '%s\n' "$page_ids" | awk 'NF { n++ } END { print n + 0 }')
    if [ "$count" -lt 100 ]; then
      break
    fi
    page=$((page + 1))
  done
  printf '%s\n' "$ids"
}

run_is_active() {
  local run_id="$1"
  local active="$2"
  printf '%s\n' "$active" | awk -v id="$run_id" '$0 == id { found = 1 } END { exit found ? 0 : 1 }'
}

if ! active_runs=$(in_progress_runs); then
  echo "Refusing leftover cleanup because the active-run lookup failed" >&2
  exit 1
fi

cluster_run_id() {
  local cluster="$1"
  local output
  if ! output=$(aws eks describe-cluster --name "$cluster" --query 'cluster.tags."github-run-id"' --output text 2>&1); then
    # A cluster can disappear between list-clusters and describe-cluster.
    if printf '%s' "$output" | grep -q 'ResourceNotFoundException'; then
      printf '%s\n' "GONE"
      return 0
    fi
    echo "Could not read ownership for $cluster; refusing to delete it" >&2
    return 1
  fi
  printf '%s\n' "$output"
}

if ! clusters=$(leftover_clusters); then
  echo "Refusing leftover cleanup because the cluster list could not be read" >&2
  exit 1
fi

for cluster in $clusters; do
  if ! run_id=$(cluster_run_id "$cluster"); then
    exit 1
  fi
  if [ "$run_id" = "GONE" ]; then
    echo "Cluster $cluster disappeared before ownership could be read"
    continue
  fi
  if [ -n "$run_id" ] && [ "$run_id" != "None" ] && [ "$run_id" != "${GITHUB_RUN_ID}" ]; then
    if run_is_active "$run_id" "$active_runs"; then
      echo "Skipping $cluster; workflow run $run_id is still in progress"
      continue
    fi
  fi

  echo "Cleaning leftover cluster $cluster"
  instance_ids=$(aws ec2 describe-instances \
    --filters "Name=tag:kubernetes.io/cluster/${cluster},Values=owned" \
              "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    --query 'Reservations[].Instances[].InstanceId' --output text)
  if [ -n "$instance_ids" ] && [ "$instance_ids" != "None" ]; then
    echo "Terminating instances: $instance_ids"
    aws ec2 terminate-instances --instance-ids $instance_ids >/dev/null
  fi
  profiles=$(aws eks list-fargate-profiles --cluster-name "$cluster" --query 'fargateProfileNames' --output text || true)
  for profile in $profiles; do
    if [ -n "$profile" ] && [ "$profile" != "None" ]; then
      aws eks delete-fargate-profile --cluster-name "$cluster" --fargate-profile-name "$profile" || true
    fi
  done
  aws eks wait fargate-profile-deleted --cluster-name "$cluster" --fargate-profile-name a-bootstrap 2>/dev/null || true
  status=$(aws eks describe-cluster --name "$cluster" --query 'cluster.status' --output text 2>/dev/null || echo GONE)
  if [ "$status" != "DELETING" ] && [ "$status" != "GONE" ]; then
    deleted=0
    attempt=0
    while [ "$attempt" -lt 12 ]; do
      if aws eks delete-cluster --name "$cluster"; then
        deleted=1
        break
      fi
      status=$(aws eks describe-cluster --name "$cluster" --query 'cluster.status' --output text 2>/dev/null || echo GONE)
      if [ "$status" = "DELETING" ] || [ "$status" = "GONE" ]; then
        deleted=1
        break
      fi
      echo "Cluster $cluster is $status; retrying delete"
      attempt=$((attempt + 1))
      sleep 15
    done
    if [ "$deleted" -ne 1 ]; then
      echo "Failed to delete cluster $cluster"
      exit 1
    fi
  fi
  aws eks wait cluster-deleted --name "$cluster"
  echo "Cluster $cluster is gone"
done

remaining=""
i=0
while [ "$i" -lt 12 ]; do
  remaining=""
  if ! clusters=$(leftover_clusters); then
    echo "Refusing to report cleanup success because the cluster list could not be read" >&2
    exit 1
  fi
  for cluster in $clusters; do
    if ! run_id=$(cluster_run_id "$cluster"); then
      exit 1
    fi
    if [ "$run_id" = "GONE" ]; then
      continue
    fi
    if [ -n "$run_id" ] && [ "$run_id" != "None" ] && [ "$run_id" != "${GITHUB_RUN_ID}" ]; then
      if run_is_active "$run_id" "$active_runs"; then
        continue
      fi
    fi
    remaining="${remaining}${remaining:+$'\n'}${cluster}"
  done
  if [ -z "$remaining" ]; then
    break
  fi
  echo "Waiting for e2e-osh cluster list to clear:"
  echo "$remaining"
  i=$((i + 1))
  sleep 10
done
if [ -n "$remaining" ]; then
  echo "e2e-osh clusters still present:"
  echo "$remaining"
  exit 1
fi
echo "No leftover e2e-osh clusters remain"
