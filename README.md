# Scalable & Highly Available Web Application on AWS

**AWS Certified Solutions Architect – Associate · Graduation Project (Project 1)**  
Author: **AMEER OSAMA ELSAYED**    · Date: 26/12/2026 · Region: `us-east-1`

---

## 1. Overview

A production-style web application hosted on EC2 instances inside a custom VPC that spans **two Availability Zones**. All compute and data live in **private subnets**; the only public entry points are CloudFront and the Application Load Balancer (ALB), which is protected by AWS WAF.

**Goals**

| Goal | How it is achieved |
|---|---|
| High availability | Two AZs, ALB, Auto Scaling Group, RDS Multi-AZ, one NAT Gateway per AZ |
| Scalability | Auto Scaling with target tracking, CloudFront caching for static content |
| Security | Private subnets, layered Security Groups + NACLs, WAF, encryption, no bastion host |
| Low latency | CloudFront edge caching for static assets |
| Operability | CloudWatch dashboard and alarms, SNS email notifications, Session Manager access |

---

## 2. Architecture Diagram

![Solution architecture](docs/architecture.svg)

---

## 3. Request Flow

1. The user resolves the site name through **Route 53** (alias record to CloudFront).
2. **CloudFront** serves cached static files (`/static/*`) from a **private S3 bucket** using Origin Access Control (OAC).
3. Dynamic requests go to the **ALB** through the Internet Gateway. **AWS WAF** inspects each request first.
4. The ALB forwards healthy requests to **EC2 instances in private subnets**, spread across both AZs.
5. The application reads and writes data in **RDS MySQL** (Multi-AZ) in the private DB subnets.
6. Instances reach the internet for updates only **outbound** through the **NAT Gateway** in their AZ.
7. Administrators connect to instances with **Systems Manager Session Manager** (no SSH keys, no open port 22).

> **Note on DNS:** the Route 53 alias record points to CloudFront, whose default origin is the ALB. This keeps Route 53 as the DNS entry point and adds edge caching in front of the ALB. The Route 53 health check monitors the site's `/health` path.

---

## 4. Network Design

| Component | CIDR | AZ | Purpose |
|---|---|---|---|
| VPC | `10.0.0.0/16` | Region | Isolated network |
| Public subnet A | `10.0.1.0/24` | us-east-1a | ALB node, NAT Gateway |
| Public subnet B | `10.0.2.0/24` | us-east-1b | ALB node, NAT Gateway |
| Private app subnet A | `10.0.11.0/24` | us-east-1a | EC2 (Auto Scaling) |
| Private app subnet B | `10.0.12.0/24` | us-east-1b | EC2 (Auto Scaling) |
| Private DB subnet A | `10.0.21.0/24` | us-east-1a | RDS primary |
| Private DB subnet B | `10.0.22.0/24` | us-east-1b | RDS standby |

**Route tables**

| Route table | Associated subnets | Routes |
|---|---|---|
| `rt-public` | Public A, B | `10.0.0.0/16 → local`, `0.0.0.0/0 → Internet Gateway` |
| `rt-private-a` | Private app A, DB A | `10.0.0.0/16 → local`, `0.0.0.0/0 → NAT Gateway A`, `S3 prefix list → S3 Gateway Endpoint` |
| `rt-private-b` | Private app B, DB B | `10.0.0.0/16 → local`, `0.0.0.0/0 → NAT Gateway B`, `S3 prefix list → S3 Gateway Endpoint` |

Each private route table points to the NAT Gateway **in the same AZ**, so an AZ failure does not cut off the other AZ's outbound access.

---

## 5. AWS Services and Why They Were Chosen

| Service | Role in the solution | Why |
|---|---|---|
| **VPC** | Network foundation | Full control over subnets, routing and isolation |
| **Internet Gateway** | Internet access for public subnets | Required for the ALB to receive traffic |
| **NAT Gateway (x2)** | Outbound-only internet for private subnets | Managed and scalable; one per AZ for fault tolerance |
| **S3 Gateway Endpoint** | Private path to S3 | Free, avoids NAT data-processing charges |
| **EC2 + Launch Template** | Application servers | Defines AMI, instance type, IAM role, user data, IMDSv2 |
| **Auto Scaling Group** | Elasticity and self-healing | Replaces unhealthy instances, scales with load |
| **Application Load Balancer** | Layer 7 load balancing | Health checks, distributes across AZs |
| **AWS WAF** | Web application firewall on the ALB | Managed rules against common OWASP Top 10 risks |
| **CloudFront** | CDN | Caches static assets, lowers latency and origin load |
| **S3** | Static assets | Durable, cheap, private with OAC |
| **RDS MySQL Multi-AZ** | Relational database | Automatic failover, automated backups |
| **Route 53** | DNS | Alias record and health check |
| **Systems Manager** | Session Manager | Secure shell access without a bastion host or open ports |
| **CloudWatch + SNS** | Monitoring and alerting | Dashboard, alarms, email notifications |
| **KMS + Secrets Manager** | Encryption and secrets | RDS storage encryption; RDS-managed master password |

---

## 6. Security Design

### 6.1 Defense in depth

| Layer | Control |
|---|---|
| Edge | CloudFront (HTTPS) |
| Application | AWS WAF on the ALB |
| Network | Public/private subnet separation, NACLs |
| Instance | Security Groups (least privilege, SG-to-SG rules) |
| Identity | IAM role for EC2 (no access keys), Session Manager |
| Data | RDS encryption at rest (KMS), TLS in transit, private S3 bucket |

### 6.2 Security Groups (stateful)

| Security Group | Inbound | Outbound |
|---|---|---|
| `alb-sg` | 443 (and 80 for redirect) from the **CloudFront origin-facing managed prefix list** | To `app-sg` on port 80 |
| `app-sg` | 80 from `alb-sg` only | 443 to internet via NAT (updates, SSM); 3306 to `db-sg` |
| `db-sg` | 3306 from `app-sg` only | None required |

### 6.3 Network ACLs (stateless, subnet level)

NACLs are stateless, so return traffic on **ephemeral ports (1024–65535)** is allowed explicitly.

| NACL | Inbound | Outbound |
|---|---|---|
| Public | 80, 443 from `0.0.0.0/0`; 1024–65535 from `0.0.0.0/0` | 80, 443 and 1024–65535 to `0.0.0.0/0`; 80 to app subnets |
| Private app | 80 from public subnets; 1024–65535 from `0.0.0.0/0` | 80, 443 to `0.0.0.0/0`; 3306 to DB subnets; 1024–65535 to public subnets |
| Private DB | 3306 from app subnets | 1024–65535 to app subnets |

### 6.4 AWS WAF

Attached to the ALB (regional web ACL) with:

- `AWSManagedRulesCommonRuleSet`
- `AWSManagedRulesSQLiRuleSet`
- `AWSManagedRulesKnownBadInputsRuleSet`
- A rate-based rule to limit requests per IP

### 6.5 Other controls

- EC2 instances have **no public IP** and **no SSH key**; access is through Session Manager (IAM role `AmazonSSMManagedInstanceCore`).
- **IMDSv2 required** on the launch template.
- RDS is **not publicly accessible**, storage is **encrypted with KMS**, and the master password is **managed by Secrets Manager**.
- The S3 bucket blocks all public access; only CloudFront can read it through OAC.

---

## 7. High Availability and Scalability

| Failure / event | Behaviour |
|---|---|
| An EC2 instance fails | ALB stops sending traffic to it; the ASG launches a replacement (ELB health checks) |
| An entire AZ fails | The ALB and ASG continue in the other AZ; RDS fails over to the standby |
| Traffic spike | ASG adds instances (target tracking, up to the max) |
| Traffic drops | ASG removes instances to reduce cost |
| Static content demand | Served from CloudFront edge locations, not from EC2 |

**Auto Scaling Group settings**

| Setting | Value |
|---|---|
| Subnets | Private app A and B |
| Min / Desired / Max | 2 / 2 / 4 |
| Health check type | ELB, grace period 120 s |
| Scaling policy | Target tracking: average CPU at 50% |
| Step scaling | Policy driven by a CloudWatch alarm on ALB `RequestCountPerTarget`: moderate breach adds 1 instance, large breach adds 2 (example thresholds; tune with load testing). It uses a different metric from the CPU policy, so the two policies do not conflict |
| Optional | Scheduled scaling for predictable peaks |

### Application Load Balancer listener rules

| Listener | Rule | Action |
|---|---|---|
| HTTP : 80 | Default | Redirect to HTTPS : 443 (when an ACM certificate is used) |
| HTTPS : 443 | Default | Forward to target group `tg-web` (HTTP 80, health check `/health`) |

For a demo without a custom domain, use a single HTTP : 80 listener that forwards to `tg-web`. The target group deregistration delay and the health check thresholds are left at sensible defaults and can be tuned during load testing.

---

## 8. Monitoring and Alerting

**CloudWatch dashboard widgets:** ALB request count and 5xx errors, target response time, healthy/unhealthy host count, ASG instance count, average EC2 CPU, RDS CPU, connections and free storage.

| Alarm | Condition | Action |
|---|---|---|
| High CPU | ASG average CPU above 80% for 5 min | SNS email |
| Unhealthy targets | `UnHealthyHostCount` above 0 | SNS email |
| ALB 5xx errors | 5xx count above threshold | SNS email |
| RDS CPU | Above 80% | SNS email |
| RDS free storage | Below threshold | SNS email |
| Route 53 health check | Failed | SNS email |

---

## 9. Deployment Steps (Console)

1. **VPC:** create the VPC, 6 subnets, Internet Gateway, 2 NAT Gateways (with Elastic IPs), route tables and the S3 Gateway Endpoint (Section 4).
2. **Security Groups and NACLs:** create `alb-sg`, `app-sg`, `db-sg` and the three NACLs (Section 6).
3. **IAM:** create an EC2 role with `AmazonSSMManagedInstanceCore` and an instance profile.
4. **RDS:** create a DB subnet group (private DB subnets), then an RDS MySQL instance with **Multi-AZ**, encryption enabled, no public access, `db-sg`, and the Secrets Manager managed password.
5. **Launch Template:** Amazon Linux 2023, `t3.micro`, `app-sg`, instance profile, IMDSv2 required, user data from [`scripts/user-data.sh`](scripts/user-data.sh).
6. **ALB:** internet-facing, public subnets, `alb-sg`; target group on port 80 with health check path `/health`; configure the listener rules from Section 7.
7. **Auto Scaling Group:** use the launch template, private app subnets, attach the target group, apply the settings in Section 7.
8. **WAF:** create a web ACL with the rules in Section 6.4 and associate it with the ALB.
9. **S3 + CloudFront:** private bucket for static files; CloudFront distribution with two origins (S3 through OAC for `/static/*`, ALB for the default behavior).
10. **Route 53:** alias A record to the CloudFront distribution and a health check on `/health`.
11. **CloudWatch + SNS:** create the SNS topic with an email subscription, the dashboard and the alarms (Section 8).

> **HTTPS:** with a custom domain, issue an ACM certificate (in `us-east-1` for CloudFront) and use HTTPS between viewers and CloudFront, and between CloudFront and the ALB. Without a domain, a demo can use the default `*.cloudfront.net` name.

---

## 10. Validation Plan

| Test | Expected result |
|---|---|
| Open the site several times | The page alternates between instance IDs and both AZs |
| Open `/health` | Returns `OK` |
| Terminate one EC2 instance | The ASG launches a replacement; the site stays available |
| Generate CPU load (Session Manager: `for i in $(seq $(nproc)); do yes > /dev/null & done`) | CPU alarm fires; ASG scales out |
| Reboot RDS with **failover** | The standby is promoted; the application reconnects |
| Test DB connectivity from an instance (`mysql -h <endpoint> -u admin -p`) | Connection succeeds only from the app tier |
| Try to reach an instance or the DB directly from the internet | Fails: no public IP and no inbound rule |
| Send a SQL-injection-like request | Blocked by WAF (403) |
| Load a static file (`/static/logo.png`) twice | The second response is served from CloudFront cache (`X-Cache: Hit from cloudfront`) |

---

## 11. Cost Considerations

The main cost drivers are: **NAT Gateways** (hourly + per-GB), the **ALB**, **RDS Multi-AZ**, and the **EC2 instances**. Estimate with the [AWS Pricing Calculator](https://calculator.aws/).

- Use the S3 Gateway Endpoint so S3 traffic does not pay NAT data-processing charges.
- For a short demo, a single NAT Gateway is cheaper but reduces availability; this design uses one per AZ for production-grade resilience.
- Use Savings Plans or Reserved Instances for the steady baseline in production.
- **Delete everything after the demo** (order: ASG → ALB → RDS → NAT Gateways → release Elastic IPs → CloudFront → S3 → VPC).

---

## 12. Well-Architected Framework Mapping

| Pillar | How the design addresses it |
|---|---|
| Operational Excellence | CloudWatch dashboard and alarms, Session Manager, launch template for repeatable instances |
| Security | Private subnets, SG and NACL layers, WAF, KMS, no long-term credentials |
| Reliability | Multi-AZ everywhere, health checks, self-healing ASG, automated RDS backups |
| Performance Efficiency | CloudFront caching, right-sized instances, auto scaling |
| Cost Optimization | Elastic scaling, S3 endpoint, managed services |
| Sustainability | Scale in when idle, managed services, right-sizing |

---

## 13. Future Improvements

- Describe the infrastructure as code with CloudFormation or Terraform.
- Add an RDS read replica or ElastiCache for read-heavy workloads.
- Add a CI/CD pipeline for AMI and application updates.
- Add VPC Flow Logs and CloudTrail for auditing.
- Add a DR region with Route 53 failover.

---

## Repository Structure

```
.
├── README.md
├── docs/
│   └── architecture.svg
└── scripts/
    └── user-data.sh
```
