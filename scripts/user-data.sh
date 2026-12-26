#!/bin/bash
# EC2 user data for Amazon Linux 2023
# Installs Apache, publishes a page showing which instance/AZ served the request,
# and exposes /health for the ALB target group health check.
set -euxo pipefail

dnf update -y
dnf install -y httpd mariadb105   # mariadb105 = MySQL client, used to test RDS connectivity
systemctl enable --now httpd

# IMDSv2: request a session token, then read instance metadata
TOKEN=$(curl -s -X PUT "http://169.254.169.254/latest/api/token" \
  -H "X-aws-ec2-metadata-token-ttl-seconds: 300")
INSTANCE_ID=$(curl -s -H "X-aws-ec2-metadata-token: $TOKEN" \
  http://169.254.169.254/latest/meta-data/instance-id)
AZ=$(curl -s -H "X-aws-ec2-metadata-token: $TOKEN" \
  http://169.254.169.254/latest/meta-data/placement/availability-zone)

cat > /var/www/html/index.html <<EOF
<!DOCTYPE html>
<html lang="en">
<head><meta charset="utf-8"><title>Scalable Web App</title></head>
<body style="font-family: Arial, sans-serif; text-align: center; margin-top: 80px;">
  <h1>Scalable Web Application on AWS</h1>
  <p>Served by instance: <b>${INSTANCE_ID}</b></p>
  <p>Availability Zone: <b>${AZ}</b></p>
  <p><img src="/static/logo.png" alt="" onerror="this.style.display='none'"></p>
</body>
</html>
EOF

# Health check endpoint used by the ALB target group
echo "OK" > /var/www/html/health
