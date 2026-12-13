# ---- baseline hardening, shared by every VM (inserted into each user-data) ----
# Expects PREFIX and REGION to be set. Contains no secrets: secrets are read
# from SSM Parameter Store at boot with the instance role.
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a   # never block on the "restart services?" prompt
apt-get update -y
apt-get -y -o Dpkg::Options::=--force-confold upgrade
apt-get install -y unattended-upgrades jq curl ca-certificates gnupg
dpkg-reconfigure -f noninteractive unattended-upgrades

# No SSH daemon: there is no key pair and no port 22 rule; admins use SSM.
systemctl disable --now ssh.socket ssh.service 2>/dev/null || true

cat > /etc/sysctl.d/90-hardening.conf <<'SYSCTL'
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.conf.all.log_martians = 1
net.ipv4.tcp_syncookies = 1
kernel.kptr_restrict = 2
kernel.dmesg_restrict = 1
fs.protected_symlinks = 1
fs.protected_hardlinks = 1
SYSCTL
sysctl --system >/dev/null

# AWS CLI v2 (Ubuntu 24.04 ships no apt package for it)
snap install aws-cli --classic
ln -sf /snap/bin/aws /usr/local/bin/aws

ssm_get() { aws ssm get-parameter --region "$REGION" --with-decryption --name "/$PREFIX/$1" --query Parameter.Value --output text; }
imds() {
  local t
  t=$(curl -sX PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 300')
  curl -s -H "X-aws-ec2-metadata-token: $t" "http://169.254.169.254/latest/meta-data/$1"
}
# ---- end of baseline hardening ----
