# MFA on the default login flow.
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
  inherit (import ./common.nix { inherit config lib options pkgs; })
    mkBlueprint
    metaApply
    ;

  # MFA: tighten the default flow's validation stage (created by the
  # default blueprints, applied first through metaapplyblueprint).
  mfa = cfg.mfa;

  mfaSetupStage = {
    webauthn = [ "authentik_stages_authenticator_webauthn.authenticatorwebauthnstage" "default-authenticator-webauthn-setup" "Default - WebAuthn MFA setup flow" ];
    totp = [ "authentik_stages_authenticator_totp.authenticatortotpstage" "default-authenticator-totp-setup" "Default - TOTP MFA setup flow" ];
  };
  mfaBlueprint = mkBlueprint "firn-mfa" (
    metaApply "Default - Authentication flow"
    ++ concatMap (m: metaApply (elemAt mfaSetupStage.${m} 2)) mfa.methods
    ++ optionals mfa.recoveryCodes (metaApply "Default - Static MFA setup flow")
    ++ [
      "  - model: authentik_stages_authenticator_validate.authenticatorvalidatestage"
      "    identifiers:"
      "      name: default-authentication-mfa-validation"
      "    state: present"
      "    attrs:"
      "      not_configured_action: configure"
      "      device_classes: [${concatStringsSep ", " (mfa.methods ++ optional mfa.recoveryCodes "static")}]"
      "      configuration_stages:"
    ]
    ++ map (m: "        - !Find [${elemAt mfaSetupStage.${m} 0}, [name, ${elemAt mfaSetupStage.${m} 1}]]") mfa.methods
  );
in
{
  options.services.firn.authentik = {
    mfa = {
      enforce = mkEnableOption ''
        requiring a second factor on every login through the default
        authentication flow. Users without one are asked to enroll one of
        `methods` on their next login. API tokens are unaffected'';

      methods = mkOption {
        type = types.nonEmptyListOf (types.enum [ "webauthn" "totp" ]);
        default = [ "webauthn" "totp" ];
        description = ''
          Factors offered at enrollment and accepted at login: webauthn
          (passkeys, security keys, platform authenticators) and totp
          (authenticator apps).
        '';
      };

      recoveryCodes = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Accept static recovery codes as the second factor. Users create
          them in their settings (MFA devices) once they have a primary
          factor; they are not offered as the only factor at enrollment.
        '';
      };
    };
  };

  config = mkIf cfg.enable (mkMerge [
    (mkIf mfa.enforce {
      services.firn.authentik.generatedBlueprints."firn-mfa.yaml" = mfaBlueprint;
    })
  ]);
}
