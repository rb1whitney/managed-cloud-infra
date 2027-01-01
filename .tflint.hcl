plugin "terraform" {
  enabled = true
  preset  = "recommended"
}

# Layout and naming from the HashiCorp style guide, on top of the recommended rules. CI runs them all.
rule "terraform_standard_module_structure" {
  enabled = true
}

rule "terraform_documented_variables" {
  enabled = true
}

rule "terraform_documented_outputs" {
  enabled = true
}

rule "terraform_naming_convention" {
  enabled = true
}
