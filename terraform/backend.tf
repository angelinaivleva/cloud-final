# Remote state in the versioned, encrypted, private bucket created by
# terraform/bootstrap. S3-native locking (use_lockfile) needs no DynamoDB.
# The bucket name contains the account id, so it is passed at init time:
#   terraform init -backend-config="bucket=ci-angelina-ivleva-0834-tfstate-<ACCOUNT_ID>"
terraform {
  backend "s3" {
    key          = "ci-angelina-ivleva-0834/platform.tfstate"
    region       = "eu-central-1"
    encrypt      = true
    use_lockfile = true
  }
}
