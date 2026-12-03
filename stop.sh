cd ~/k3s-platform/terraform
aws ec2 stop-instances --instance-ids $(terraform output -raw instance_id)
cd ~/k3s-platform
