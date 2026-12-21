terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region              = "ap-southeast-2"
  profile             = "turnaround"
  allowed_account_ids = ["930900578455"]
}

variable "admin_ip" {
  type = string
  validation {
    condition     = can(cidrnetmask("${var.admin_ip}/32"))
    error_message = "Provide a single IPv4 address."
  }
}

data "aws_vpc" "default" {
  default = true
}
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"]
  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-arm64-server-*"]
  }
}
data "aws_eip" "site" {
  id = "eipalloc-09c3d5933b79fab2f"
}

resource "aws_key_pair" "admin" {
  key_name   = "turnaround-admin"
  public_key = file(pathexpand("~/.ssh/id_ed25519.pub"))
}

resource "aws_security_group" "web" {
  name   = "turnaround-production-web"
  vpc_id = data.aws_vpc.default.id
  dynamic "ingress" {
    for_each = toset(["22", "80", "443"])
    content {
      protocol    = "tcp"
      from_port   = tonumber(ingress.value)
      to_port     = tonumber(ingress.value)
      cidr_blocks = ingress.value == "22" ? ["${var.admin_ip}/32"] : ["0.0.0.0/0"]
    }
  }
  egress {
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_instance" "site" {
  ami                     = data.aws_ami.ubuntu.id
  instance_type           = "t4g.micro"
  key_name                = aws_key_pair.admin.key_name
  vpc_security_group_ids  = [aws_security_group.web.id]
  disable_api_termination = true
  credit_specification {
    cpu_credits = "standard"
  }
  metadata_options {
    http_tokens = "required"
  }
  root_block_device {
    volume_type           = "gp3"
    volume_size           = 12
    encrypted             = true
    delete_on_termination = false
  }
  tags = { Name = "turnaround-production" }
  lifecycle {
    prevent_destroy = true
    ignore_changes  = [ami]
  }
}
resource "aws_eip_association" "site" {
  allocation_id       = data.aws_eip.site.id
  instance_id         = aws_instance.site.id
  allow_reassociation = false
}
output "instance_id" {
  value = aws_instance.site.id
}
