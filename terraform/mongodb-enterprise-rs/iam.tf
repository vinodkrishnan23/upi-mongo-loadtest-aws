# Session Manager is the recommended way to reach nodes without opening SSH (MongoDB ops teams often prefer SSM).

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "mongodb" {
  name_prefix        = "${var.replica_set_name}-mongo-"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.mongodb.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "ssm_mongodb_keyfile" {
  statement {
    sid    = "ReadMongoKeyfileParameter"
    effect = "Allow"
    actions = [
      "ssm:GetParameter",
      "ssm:GetParameters",
    ]
    resources = concat(
      [aws_ssm_parameter.mongodb_keyfile.arn],
      [for p in aws_ssm_parameter.mongodb_initial_root_password : p.arn]
    )
  }
}

resource "aws_iam_role_policy" "mongodb_ssm_keyfile" {
  name_prefix = "${var.replica_set_name}-ssm-keyfile-"
  role        = aws_iam_role.mongodb.id
  policy      = data.aws_iam_policy_document.ssm_mongodb_keyfile.json
}

resource "aws_iam_instance_profile" "mongodb" {
  name_prefix = "${var.replica_set_name}-mongo-"
  role        = aws_iam_role.mongodb.name
}
