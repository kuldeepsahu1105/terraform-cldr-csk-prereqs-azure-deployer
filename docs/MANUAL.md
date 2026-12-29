# Operator manual

Read it in the terminal with `make man`, or one topic with `make man TOPIC=<name>`.
Run commands from the repository root.

## quickstart

NAME
    Create the Azure prerequisites for one stack (Make + YAML).

SYNOPSIS
    az login
    terraform init
    terraform workspace new <PREFIX>        (later runs: workspace select)
    cp terraform-inputs.yaml.sample terraform-inputs.<PREFIX>.yaml
    vi terraform-inputs.<PREFIX>.yaml
    make validate
    make plan PREFIX=<PREFIX> YAML_CONFIG=terraform-inputs.<PREFIX>.yaml PLAN_FILE=<PREFIX>.tfplan
    make apply PREFIX=<PREFIX> PLAN_FILE=<PREFIX>.tfplan

VERIFY IN THE FILE
    prefix (must match PREFIX and the workspace), domain, parent zone,
    trusted CIDRs and SSH public key. Keep secrets out of YAML.

## plan

NAME
    Review and apply changes.

COMMANDS
    make plan PREFIX=x YAML_CONFIG=file PLAN_FILE=new.tfplan
    terraform show new.tfplan
    make apply PREFIX=x PLAN_FILE=new.tfplan

EXPECTED OUTPUT
    `make apply` applies exactly the saved plan. It stops if the plan's prefix or
    workspace differs, or if it would destroy a protected admin entry point.

## outputs

NAME
    Results after apply.

COMMANDS
    terraform output

FILES
    <PREFIX>-csk-prereqs.json         Input for the Azure E2E repository
    <PREFIX>-azure-credentials.json   Secret; transfer securely, then remove

## checks

NAME
    Local checks, no deployment.

COMMANDS
    make fmt-check
    make init          Backend disabled; reinitialize your backend before deploying
    make validate
    make check         All repository checks and tests

## destroy

NAME
    Remove a stack. There is no `make destroy`.

BEFORE YOU RUN IT
    Remove the clusters and products first, then follow the teardown guidance in
    docs/README-operational-reference.md.

## errors

NAME
    Frequent failures and the next command.

    Workspace or prefix mismatch
        terraform workspace select <PREFIX>, then create a new plan.

    Plan file already exists
        Use a new PLAN_FILE name.

SEE ALSO
    README.md, docs/ccf-azure-prerequisites-runbook.md
