variable "my_ip" { type = string }

data "aws_vpc" "default" { default = true }

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"]
  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
}

resource "aws_key_pair" "k3s" {
  key_name   = "k3s-platform"
  public_key = file(pathexpand("~/.ssh/k3s-aws.pub"))
}

resource "aws_security_group" "k3s" {
  name        = "k3s-platform"
  description = "k3s node, only reachable from my IP"
  vpc_id      = data.aws_vpc.default.id

  dynamic "ingress" {
    for_each = [22, 6443, 30080, 30300]
    content {
      from_port   = ingress.value
      to_port     = ingress.value
      protocol    = "tcp"
      cidr_blocks = [var.my_ip]
    }
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_instance" "k3s" {
  ami                         = data.aws_ami.ubuntu.id
  instance_type               = "t3.medium"
  subnet_id                   = data.aws_subnets.default.ids[0]
  vpc_security_group_ids      = [aws_security_group.k3s.id]
  key_name                    = aws_key_pair.k3s.key_name
  associate_public_ip_address = true

  root_block_device {
    volume_size = 20
    volume_type = "gp3"
  }

  tags = { Name = "k3s-platform" }
  lifecycle {
    ignore_changes = [ami, associate_public_ip_address]
  }
}

output "instance_id" { value = aws_instance.k3s.id }
output "public_ip" { value = aws_instance.k3s.public_ip }
