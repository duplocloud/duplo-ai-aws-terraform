output "runtime_arn" {
  description = "ARN of the runtime. Enter it as the agent's Runtime ARN in the helpdesk (Admin > Agent SDKs)."
  value       = aws_bedrockagentcore_agent_runtime.this.agent_runtime_arn
}

output "runtime_id" {
  description = "ID of the runtime, for the AWS CLI and console. Its logs are in the log group /aws/bedrock-agentcore/runtimes/<id>-DEFAULT."
  value       = aws_bedrockagentcore_agent_runtime.this.agent_runtime_id
}

output "execution_role_arn" {
  description = "ARN of the runtime's execution role: the identity that code in each microVM runs as."
  value       = aws_iam_role.runtime.arn
}
