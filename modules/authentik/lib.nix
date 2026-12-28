# Values and helpers the topics share. Not a module: each imports it.
{
  config,
  lib,
  options,
  pkgs,
}:
with lib;
let
  cfg = config.services.firn.authentik;

  # firn web provides the nginx backbone + the services.firn.web.vhosts map
  # the admin UI registers with. firn dns provides the internal zone the
  # admin subdomain is derived from. Both via guarded `options.services ? firn.<module>`
  # checks so a host without them doesn't force the cfg namespace.
  # Integration blocks are wrapped in optionalAttrs on the option's existence
  # (options never depend on config, so no recursion): a false mkIf still
  # counts as a definition, which fails when the other module isn't imported.
  webDeclared = options.services ? firn.web;
  hasLocalweb = options.services ? firn.web && config.services.firn.web.enable;
  hasLocaldns = options.services ? firn.dns && config.services.firn.dns.enable;
  hasCloudflared = options.services ? cloudflared && config.services.cloudflared.enable;

  publicDomain = cfg.dashboard.publicDomain;

  # The local subdomain server_name for the admin UI vhost: "auth" under the
  # firn dns internal zone. null when firn dns is absent AND no explicit
  # dashboard.domain — then there's no local vhost (public access via
  # dashboard.publicDomain + cloudflared, or the host sets up nginx manually).
  # A let binding, not a config contribution, so it cannot recurse (see the
  # effectiveDomain pattern in nixos-hermes integrations-localweb).
  effectiveDomain =
    if cfg.dashboard.domain != null
    then cfg.dashboard.domain
    else if hasLocaldns
    then "auth.${config.services.firn.dns.internalDomain}"
    else null;

  # Whether the local admin vhost terminates TLS — read from the vhost, so a
  # host that sets services.firn.web.vhosts.<domain>.tls directly counts too.
  localTls =
    hasLocalweb && effectiveDomain != null
    && (config.services.firn.web.vhosts.${effectiveDomain}.tls or false);

  # Bootstrap password/hash/token are runtime files merged into the same
  # env-file assembly as cfg.secrets (effectiveSecrets), so the one-shot
  # assembly handles them with no extra plumbing.
  bootstrapSecrets =
    optionalAttrs (cfg.bootstrap.passwordFile != null) { AUTHENTIK_BOOTSTRAP_PASSWORD = cfg.bootstrap.passwordFile; }
    // optionalAttrs (cfg.bootstrap.passwordHashFile != null) { AUTHENTIK_BOOTSTRAP_PASSWORD_HASH = cfg.bootstrap.passwordHashFile; }
    // optionalAttrs (cfg.bootstrap.tokenFile != null) { AUTHENTIK_BOOTSTRAP_TOKEN = cfg.bootstrap.tokenFile; };

  # Server env-var secrets = caller secrets + bootstrap password/hash/token.
  effectiveSecrets = cfg.secrets // bootstrapSecrets;
  hasServerSecrets = effectiveSecrets != { };

  # Outpost token keys: attrset of name → tokenKeyFile for enabled outposts
  # that have a token key declared. The module auto-provisions each outpost
  # + token in authentik's DB via an `ak shell` oneshot (authentik-outpost-
  # setup), and the firn-authentik-secrets oneshot writes the per-outpost env file
  # (AUTHENTIK_TOKEN=<key>) that the outpost service reads.
  outpostTokens =
    optionalAttrs (cfg.outposts.proxy.enable && cfg.outposts.proxy.tokenKeyFile != null) {
      proxy = cfg.outposts.proxy.tokenKeyFile;
    }
    // optionalAttrs (cfg.ldap.enable && cfg.ldap.tokenKeyFile != null) {
      ldap = cfg.ldap.tokenKeyFile;
    };

  # Env files assembled by the firn-authentik-secrets oneshot from the runtime
  # secret files (raw values → `KEY=value` lines). systemd loads EnvironmentFile as
  # root before ExecStart, so root-only 0600 files are fine — the DynamicUser
  # authentik process never reads them, it gets the vars via systemd. Non-secret
  # env rides on systemd Environment instead (see below), so these files are
  # secrets only.
  secretsEnvFile = "/run/firn-authentik-secrets/env";
  outpostEnvFile = name: "/run/firn-authentik-secrets/${name}.env";

  # Whether any people or groups are declared.
  hasDeclared = cfg.users != { } || cfg.groups != { };

  q = builtins.toJSON;

  # A blueprint Authentik applies on its own. Raw YAML entries, because the
  # !Find and !KeyOf tags can't be produced by the Nix→YAML generator.
  mkBlueprint =
    name: entries:
    pkgs.writeText "${name}.yaml" (
      concatLines (
        [
          "version: 1"
          "metadata:"
          "  name: ${name}"
          "  labels:"
          "    blueprints.goauthentik.io/instantiate: \"true\""
          "entries:"
        ]
        ++ entries
      )
    );

  # Has another blueprint applied first.
  metaApply = name: [
    "  - model: authentik_blueprints.metaapplyblueprint"
    "    attrs:"
    "      identifiers:"
    "        name: ${builtins.toJSON name}"
    "      required: true"
  ];

  indentLines = n: s: concatMapStringsSep "\n" (l: if l == "" then "" else "${fixedWidthString n " " ""}${l}") (splitString "\n" s);

  # An expression policy: Python Authentik runs as a function body.
  expressionPolicy = id: name: expr: [
    "  - model: authentik_policies_expression.expressionpolicy"
    "    id: ${id}"
    "    identifiers:"
    "      name: ${name}"
    "    attrs:"
    "      expression: |"
    (indentLines 8 expr)
  ];

  # A form field; its name is "<prefix>-<id>".
  promptField = prefix: id: key: label: type: order: extra: [
    "  - model: authentik_stages_prompt.prompt"
    "    id: ${id}"
    "    identifiers:"
    "      name: ${prefix}-${id}"
    "    attrs:"
    "      field_key: ${key}"
    "      label: ${q label}"
    "      type: ${type}"
    "      required: true"
    "      placeholder: ${q label}"
    "      placeholder_expression: false"
    "      order: ${toString order}"
  ] ++ extra;

  staticField = prefix: id: text: promptField prefix id id "Done" "static" 0 [
    "      initial_value: ${q text}"
  ];

  # A stage binding whose policies run when the stage is reached (with the
  # whole plan as context), not when the flow is planned.
  lateBinding = id: target: stage: order: [
    "  - model: authentik_flows.flowstagebinding"
    "    id: ${id}"
    "    identifiers:"
    "      target: ${target}"
    "      stage: ${stage}"
    "      order: ${toString order}"
    "    attrs:"
    "      evaluate_on_plan: false"
    "      re_evaluate_policies: true"
  ];

  policyBinding = target: policy: negate: [
    "  - model: authentik_policies.policybinding"
    "    identifiers:"
    "      target: ${target}"
    "      policy: ${policy}"
    "      order: 0"
    "    attrs:"
    "      negate: ${boolToString negate}"
  ];


  # Properties from the authentik service's serviceConfig, passed to
  # `systemd-run` so the outpost-setup oneshot can run `manage.py shell` in
  # the same context as the authentik server (same user, env, state dir).
  # Same pattern as the upstream `ak` wrapper.
  akOptions = flatten (
    mapAttrsToList
      (k: vs: map (v: "--property ${k}=${if isBool v then boolToString v else toString v}") (toList vs))
      (removeAttrs config.systemd.services.authentik.serviceConfig [
        "ExecStart"
        "ExecStartPre"
        "Restart"
        "RestartSec"
        "WorkingDirectory"
      ])
  );

  managePy = "${config.services.authentik.authentikComponents.manage}/bin/manage.py";

  # For units that run as the Authentik server does: its serviceConfig, minus
  # what makes it the server.
  akServiceProperties = removeAttrs config.systemd.services.authentik.serviceConfig [
    "ExecStart"
    "ExecStartPre"
    "Restart"
    "RestartSec"
    "WorkingDirectory"
  ];

  # A Python file inside Authentik (`manage.py shell`), as an ExecStart.
  akPython =
    file:
    pkgs.writeShellScript "authentik-python" ''
      exec ${managePy} shell -c 'exec(compile(open("${file}").read(), "${baseNameOf file}", "exec"), {"__name__": "firn"})'
    '';

  # The shell command that runs a Python file inside Authentik in a transient
  # unit, as the server runs. A secret reaches the script as the systemd
  # credential "secret", never as an argument or variable other users could
  # read from /proc or `systemctl show`.
  akRun =
    {
      script,
      environment ? { },
      # Variables taken from the caller.
      passEnvironment ? [ ],
      secretFile ? null,
    }:
    concatStringsSep " \\\n  " (
      [ "${config.systemd.package}/bin/systemd-run --wait --pipe --collect" ]
      ++ akOptions
      ++ optional (secretFile != null) "--property LoadCredential=secret:${secretFile}"
      ++ mapAttrsToList (k: v: "--setenv ${escapeShellArg "${k}=${v}"}") environment
      ++ map (k: "--setenv ${k}") passEnvironment
      ++ [ "--working-directory /var/lib/authentik -- ${akPython script}" ]
    )
    + "\n";

  # A oneshot that applies config to Authentik: `<name>` at boot and on every
  # switch, `<name>-recheck` from a timer, to put back what changed in
  # Authentik since. Two units, not one with a timer: a run the timer starts
  # while a switch is stopping units is the old unit's, and a switch's start
  # of a unit that's already running joins that run. So the switch's unit
  # waits for the recheck, then runs as the new one. And the recheck starts
  # nothing else: what it wanted would be started as the old unit too, and
  # stay (the migrations of the version before, on an upgrade). It skips
  # its turn when Authentik isn't up.
  akApplied =
    name:
    {
      description,
      script,
      environment,
      after ? [ ],
      # Started with the switch's unit.
      wants ? [ ],
      serviceConfig ? { },
      recheck ? true,
    }:
    let
      unit = {
        inherit environment;
        serviceConfig =
          akServiceProperties
          // {
            Type = "oneshot";
            ExecStart = akPython script;
            WorkingDirectory = "/var/lib/authentik";
            TimeoutStartSec = 300;
          }
          // serviceConfig;
      };
      base = [ "authentik-migrate.service" ];
    in
    {
      services.${name} = unit // {
        inherit description;
        after = base ++ after ++ optional recheck "${name}-recheck.service";
        wants = base ++ wants;
        # Not RemainAfterExit: every switch starts it, through
        # multi-user.target.
        wantedBy = [ "multi-user.target" ];
      };
      services."${name}-recheck" = mkIf recheck (
        unit
        // {
          description = "${description}, again";
          after = base ++ after;
          serviceConfig = unit.serviceConfig // {
            ExecCondition = map (u: "+${config.systemd.package}/bin/systemctl is-active --quiet ${u}") [
              "authentik-migrate.service"
              "authentik.service"
            ];
          };
        }
      );
      timers."${name}-recheck" = mkIf recheck {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "5min";
          OnUnitInactiveSec = "5min";
        };
      };
    };
in
{
  inherit
    webDeclared
    hasLocalweb
    hasLocaldns
    hasCloudflared
    publicDomain
    effectiveDomain
    localTls
    effectiveSecrets
    hasServerSecrets
    outpostTokens
    secretsEnvFile
    outpostEnvFile
    hasDeclared
    q
    mkBlueprint
    metaApply
    expressionPolicy
    promptField
    staticField
    lateBinding
    policyBinding
    akOptions
    managePy
    akServiceProperties
    akPython
    akRun
    akApplied
    ;
}
