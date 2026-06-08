# Managed Postgres for Vigil's history. Replaces the in-cluster StatefulSet —
# the app just consumes a DSN, so this is a drop-in source change. Fully
# Terraform-managed, so `terraform destroy` cleans it up (no orphan risk).

resource "random_password" "db" {
  length  = 24
  special = false # keep the DSN URL-safe without escaping
}

resource "aws_db_subnet_group" "vigil" {
  name       = "${local.name}-db"
  subnet_ids = module.vpc.public_subnets
}

# Only the EKS nodes may reach the database; not publicly accessible.
resource "aws_security_group" "db" {
  name   = "${local.name}-db"
  vpc_id = module.vpc.vpc_id

  ingress {
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [module.eks.node_security_group_id]
  }
}

resource "aws_db_instance" "vigil" {
  identifier     = "vigil"
  engine         = "postgres"
  engine_version = "17"
  instance_class = "db.t4g.micro" # ~$0.017/hr; free-tier eligible on new accounts

  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true

  db_name  = "vigil"
  username = "vigil"
  password = random_password.db.result

  db_subnet_group_name   = aws_db_subnet_group.vigil.name
  vpc_security_group_ids = [aws_security_group.db.id]
  publicly_accessible    = false

  # Demo conveniences so destroy is clean and fast — production would invert all three.
  skip_final_snapshot     = true
  backup_retention_period = 0
  deletion_protection     = false
}
