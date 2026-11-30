# Anthropic's use case form for Amazon Bedrock. AWS keeps one form per account and refuses a different one ("already
# exists with different form data"); it can never be changed or deleted (destroy only drops it from state). Cloud
# Setup reads the account's form first and sets bedrock_use_case_on_file, so a form already on file is never resent.
resource "aws_bedrock_use_case_for_model_access" "this" {
  count = trimspace(var.use_case_company_name) != "" && !var.bedrock_use_case_on_file ? 1 : 0

  form_data = jsonencode({
    companyName         = var.use_case_company_name
    companyWebsite      = var.use_case_company_website
    intendedUsers       = var.use_case_intended_users
    industryOption      = var.use_case_industry
    otherIndustryOption = ""
    useCases            = var.use_case_description
  })

  # AWS can't change a form once submitted, so later edits to these values are ignored rather than planned.
  lifecycle {
    ignore_changes = [form_data]
  }
}
