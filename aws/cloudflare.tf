locals {
  cloudflare_tunnel_hostnames = {
    dev  = "dev.terrahorse.lt"
    prod = "terrahorse.lt"
  }

  cloudflare_api_hostnames = {
    dev  = "api-dev.terrahorse.lt"
    prod = "api.terrahorse.lt"
  }

  cloudflare_dashboard_hostnames = {
    dev  = "dashboard-dev.terrahorse.lt"
    prod = "dashboard.terrahorse.lt"
  }

  cloudflare_editor_hostnames = {
    dev  = "editor-dev.terrahorse.lt"
    prod = "editor.terrahorse.lt"
  }

  cloudflare_tunnels = {
    for environment in ["dev", "prod"] : environment => {
      name               = "terrahorse-${environment}"
      hostname           = local.cloudflare_tunnel_hostnames[environment]
      api_hostname       = local.cloudflare_api_hostnames[environment]
      dashboard_hostname = local.cloudflare_dashboard_hostnames[environment]
      editor_hostname    = lookup(local.cloudflare_editor_hostnames, environment, null)
    }
  }
}

data "cloudflare_zone" "terrahorse" {
  filter = {
    name = "terrahorse.lt"

    account = {
      id = var.cloudflare_account_id
    }
  }
}

resource "cloudflare_zone_setting" "brotli" {
  zone_id    = data.cloudflare_zone.terrahorse.id
  setting_id = "brotli"
  value      = "on"
}

import {
  to = cloudflare_ruleset.response_headers
  id = "zones/${data.cloudflare_zone.terrahorse.id}/8dcc7b52fd9943e4943fdf3a9551b9b9"
}

resource "cloudflare_ruleset" "response_headers" {
  zone_id = data.cloudflare_zone.terrahorse.id
  name    = "default"
  kind    = "zone"
  phase   = "http_response_headers_transform"

  rules = concat(
    [{
      # Preserve the existing E2E rule and its Cloudflare-assigned reference.
      ref         = "6c34387a48e74f6882cc9f52d4bff7e2"
      description = "TerraHorse E2E — Prevent indexing"
      enabled     = true
      expression  = "(http.host wildcard r\"e2e.terrahorse.lt\")"
      action      = "rewrite"
      action_parameters = {
        headers = {
          "X-Robots-Tag" = {
            operation = "set"
            value     = "noindex, nofollow"
          }
        }
      }
    }],
    [
      for environment in ["dev", "prod"] : {
        ref         = "${environment}_storefront_hsts_trial"
        description = "HSTS for the ${environment} storefront"
        expression  = "(ssl and http.host eq \"${local.cloudflare_tunnel_hostnames[environment]}\")"
        action      = "rewrite"
        action_parameters = {
          headers = {
            "Strict-Transport-Security" = {
              operation = "set"
              value     = "max-age=2592000"
            }
          }
        }
      }
    ]
  )
}

resource "random_password" "cloudflare-tunnel-secret" {
  for_each = local.cloudflare_tunnels

  length  = 32
  special = false
}

resource "cloudflare_zero_trust_tunnel_cloudflared" "terrahorse" {
  for_each = local.cloudflare_tunnels

  account_id    = var.cloudflare_account_id
  name          = each.value.name
  tunnel_secret = base64encode(random_password.cloudflare-tunnel-secret[each.key].result)
  config_src    = "cloudflare"
}

resource "cloudflare_zero_trust_tunnel_cloudflared_config" "terrahorse" {
  for_each = local.cloudflare_tunnels

  account_id = var.cloudflare_account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.terrahorse[each.key].id

  config = {
    ingress = concat(
      local.ec2_environments[each.key].enable_shipment_operator ? [
        {
          hostname = each.value.hostname
          path     = "^/shipment-operator/assets/_nuxt/.*$"
          service  = "http://localhost:3210"
        },
        {
          hostname = each.value.hostname
          path     = "^/(api/shipment-operator(/.*)?|((en|lt)/)?shipment-operator(/.*)?)$"
          service  = "http://localhost:3200"
        },
      ] : [],
      [
        {
          hostname = each.value.hostname
          service  = "http://localhost:3000"
        },
        {
          hostname = each.value.dashboard_hostname
          service  = "http://localhost:9000"
        },
      ],
      each.value.editor_hostname == null ? [] : [
        {
          hostname = each.value.editor_hostname
          service  = "http://localhost:3100"
        },
      ],
      [
        {
          hostname = each.value.api_hostname
          path     = "/media/.*"
          service  = "http://localhost:8080"
        },
        {
          hostname = each.value.api_hostname
          service  = "https://localhost:8443"
          origin_request = {
            no_tls_verify = true
          }
        },
        {
          service = "http_status:404"
        },
      ],
    )
  }
}


resource "cloudflare_dns_record" "terrahorse-tunnel" {
  for_each = local.cloudflare_tunnels

  zone_id = data.cloudflare_zone.terrahorse.id
  name    = each.value.hostname
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.terrahorse[each.key].id}.cfargotunnel.com"
  ttl     = 1
  proxied = true
  comment = "TerraHorse ${each.key} Cloudflare Tunnel"
}

resource "cloudflare_dns_record" "terrahorse-api-tunnel" {
  for_each = local.cloudflare_tunnels

  zone_id = data.cloudflare_zone.terrahorse.id
  name    = each.value.api_hostname
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.terrahorse[each.key].id}.cfargotunnel.com"
  ttl     = 1
  proxied = true
  comment = "TerraHorse ${each.key} API Cloudflare Tunnel"
}

resource "cloudflare_dns_record" "terrahorse-dashboard-tunnel" {
  for_each = local.cloudflare_tunnels

  zone_id = data.cloudflare_zone.terrahorse.id
  name    = each.value.dashboard_hostname
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.terrahorse[each.key].id}.cfargotunnel.com"
  ttl     = 1
  proxied = true
  comment = "TerraHorse ${each.key} Dashboard Cloudflare Tunnel"
}

resource "cloudflare_dns_record" "terrahorse-editor-tunnel" {
  for_each = local.cloudflare_editor_hostnames

  zone_id = data.cloudflare_zone.terrahorse.id
  name    = each.value
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.terrahorse[each.key].id}.cfargotunnel.com"
  ttl     = 1
  proxied = true
  comment = "TerraHorse ${each.key} Product Editor Cloudflare Tunnel"
}

moved {
  from = random_password.cloudflare_tunnel_secret
  to   = random_password.cloudflare-tunnel-secret
}

moved {
  from = cloudflare_dns_record.terrahorse_tunnel
  to   = cloudflare_dns_record.terrahorse-tunnel
}

moved {
  from = cloudflare_dns_record.terrahorse_api_tunnel
  to   = cloudflare_dns_record.terrahorse-api-tunnel
}

data "cloudflare_zero_trust_tunnel_cloudflared_token" "terrahorse" {
  for_each = local.cloudflare_tunnels

  account_id = var.cloudflare_account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.terrahorse[each.key].id
}

output "cloudflare_tunnel_ids" {
  description = "Cloudflare tunnel IDs for the TerraHorse environments"
  value = {
    for environment, tunnel in cloudflare_zero_trust_tunnel_cloudflared.terrahorse : environment => tunnel.id
  }
}
