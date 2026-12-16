output "runtime_arn" {
  description = "ARN of the AgentCore runtime. Enter it as the agent's Runtime ARN in the helpdesk: Admin > Agent SDKs, connection type Amazon Bedrock AgentCore."
  value       = module.agentcore.runtime_arn
}

output "runtime_id" {
  description = "ID of the AgentCore runtime, for the AWS CLI and console. Its logs are in the log group /aws/bedrock-agentcore/runtimes/<id>-DEFAULT."
  value       = module.agentcore.runtime_id
}

output "execution_role_arn" {
  description = "ARN of the runtime's execution role: the identity that code in each microVM runs as."
  value       = module.agentcore.execution_role_arn
}
