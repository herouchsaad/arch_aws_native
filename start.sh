cd ~/k3s-platform/terraform
export TF_VAR_my_ip="$(curl -s https://checkip.amazonaws.com)/32"
export TF_VAR_github_repo="herouchsaad/arch_aws_native"
terraform apply -auto-approve -target=aws_security_group.k3s
IID=$(terraform output -raw instance_id)
aws ec2 start-instances --instance-ids $IID > /dev/null
aws ec2 wait instance-running --instance-ids $IID
IP=$(aws ec2 describe-instances --instance-ids $IID --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)
sleep 25
TOKEN=$(aws ecr get-login-password --region eu-west-1)
ssh -i ~/.ssh/k3s-aws -o StrictHostKeyChecking=accept-new ubuntu@$IP "export KUBECONFIG=~/.kube/config; kubectl get nodes; kubectl create secret docker-registry ecr-secret --docker-server=022071340522.dkr.ecr.eu-west-1.amazonaws.com --docker-username=AWS --docker-password='$TOKEN' --dry-run=client -o yaml | kubectl apply -f -"
echo "Instance IP: $IP"
cd ~/k3s-platform
