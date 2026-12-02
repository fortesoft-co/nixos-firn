# Reset links: an admin's way back in for someone who forgot their password
# or lost their second factor. For people in Authentik (not with
# directorySource).
{
  config,
  lib,
  options,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.services.firn.authentik;
  inherit (import ./lib.nix { inherit config lib options pkgs; })
    q
    mkBlueprint
    metaApply
    expressionPolicy
    promptField
    lateBinding
    policyBinding
    ;

  on = cfg.enable && !cfg.directorySource.enable;
  prefix = "firn-recovery";
  field = promptField "${prefix}-field";
  minLength = cfg.joining.minPasswordLength;

  # A reset link carries the person it's for (opened any other way, the flow
  # has nobody to reset and refuses). They set a new password; their second
  # factors are removed, the lost one among them, and with MFA enforced they
  # set up a new one before they're signed in.
  recoveryBlueprint = mkBlueprint "firn-recovery" (
    metaApply "Default - Brand"
    ++ optionals cfg.mfa.enforce (metaApply "firn-mfa")
    ++ expressionPolicy "has-person" "${prefix}-has-person" ''
      return request.context.get("pending_user") is not None
    ''
    ++ expressionPolicy "forget-factors" "${prefix}-forget-factors" ''
      from authentik.stages.authenticator import devices_for_user
      user = request.context.get("pending_user")
      if user is None:
          return False
      for device in devices_for_user(user, confirmed=None):
          device.delete()
      ak_logger.info("firn recovery: second factors removed", user=user.username)
      return True
    ''
    ++ [
      "  - model: authentik_policies_password.passwordpolicy"
      "    id: password-ok"
      "    identifiers:"
      "      name: ${prefix}-password"
      "    attrs:"
      "      password_field: password"
      "      length_min: ${toString minLength}"
      "      check_static_rules: true"
      "      check_have_i_been_pwned: false"
      "      check_zxcvbn: false"
      "      error_message: ${q "Use at least ${toString minLength} characters."}"
    ]
    ++ field "password" "password" "New password" "password" 0 [ ]
    ++ field "password-repeat" "password_repeat" "New password (repeat)" "password" 1 [ ]
    ++ [
      "  - model: authentik_stages_prompt.promptstage"
      "    id: details"
      "    identifiers:"
      "      name: ${prefix}-password"
      "    attrs:"
      "      fields: [!KeyOf password, !KeyOf password-repeat]"
      "      validation_policies: [!KeyOf password-ok]"
      "  - model: authentik_stages_user_write.userwritestage"
      "    id: write"
      "    identifiers:"
      "      name: ${prefix}-write"
      "    attrs:"
      "      user_creation_mode: never_create"
      "  - model: authentik_stages_deny.denystage"
      "    id: failed"
      "    identifiers:"
      "      name: ${prefix}-failed"
      "    attrs:"
      "      deny_message: \"Your second factor could not be reset. Ask an admin.\""
      "  - model: authentik_stages_user_login.userloginstage"
      "    id: login"
      "    identifiers:"
      "      name: ${prefix}-login"
      "  - model: authentik_flows.flow"
      "    id: flow"
      "    identifiers:"
      "      slug: firn-recovery"
      "    attrs:"
      "      name: Reset your password"
      "      title: Reset your password"
      "      designation: recovery"
      "      authentication: require_unauthenticated"
    ]
    ++ policyBinding "!KeyOf flow" "!KeyOf has-person" false
    ++ [
      "  - model: authentik_flows.flowstagebinding"
      "    identifiers:"
      "      target: !KeyOf flow"
      "      stage: !KeyOf details"
      "      order: 10"
      "  - model: authentik_flows.flowstagebinding"
      "    identifiers:"
      "      target: !KeyOf flow"
      "      stage: !KeyOf write"
      "      order: 20"
    ]
    ++ lateBinding "failed-binding" "!KeyOf flow" "!KeyOf failed" 25
    ++ policyBinding "!KeyOf failed-binding" "!KeyOf forget-factors" true
    ++ optionals cfg.mfa.enforce [
      "  - model: authentik_flows.flowstagebinding"
      "    identifiers:"
      "      target: !KeyOf flow"
      "      stage: !Find [authentik_stages_authenticator_validate.authenticatorvalidatestage, [name, default-authentication-mfa-validation]]"
      "      order: 30"
    ]
    ++ [
      "  - model: authentik_flows.flowstagebinding"
      "    identifiers:"
      "      target: !KeyOf flow"
      "      stage: !KeyOf login"
      "      order: 100"
      # The brand's reset flow: what the admin interface's "Create recovery
      # link" uses.
      "  - model: authentik_brands.brand"
      "    identifiers:"
      "      default: true"
      "    attrs:"
      "      flow_recovery: !KeyOf flow"
    ]
  );
in
{
  config = mkIf on {
    services.firn.authentik.generatedBlueprints."firn-recovery.yaml" = recoveryBlueprint;
  };
}
