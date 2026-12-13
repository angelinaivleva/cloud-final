#!/usr/bin/env bash
# Teardown proof: list anything still tagged with the prefix or still billing.
. "$(dirname "$0")/lib.sh"
echo "== running/stopped instances";  aws ec2 describe-instances --filters "Name=tag:Project,Values=$PREFIX" "Name=instance-state-name,Values=pending,running,stopping,stopped" --query 'Reservations[].Instances[].InstanceId' --output text
echo "== volumes";        aws ec2 describe-volumes --filters "Name=tag:Project,Values=$PREFIX" --query 'Volumes[].VolumeId' --output text
echo "== snapshots (DLM, kept ${BACKUP_RETENTION_DAYS:-14} d unless deleted)"; aws ec2 describe-snapshots --owner-ids self --filters "Name=tag:Project,Values=$PREFIX" --query 'Snapshots[].[SnapshotId,StartTime]' --output text
echo "== load balancers"; aws elbv2 describe-load-balancers --query "LoadBalancers[?starts_with(LoadBalancerName,'ci-angelina')].LoadBalancerName" --output text
echo "== elastic IPs";    aws ec2 describe-addresses --query 'Addresses[].PublicIp' --output text
echo "== buckets";        aws s3api list-buckets --query "Buckets[?starts_with(Name,'$PREFIX')].Name" --output text
echo "== resource groups tagging API (anything else with the tag)"
aws resourcegroupstaggingapi get-resources --tag-filters "Key=Project,Values=$PREFIX" --query 'ResourceTagMappingList[].ResourceARN' --output text
echo "(only the tfstate bucket and the SSM parameters are expected to remain)"
