# Dev Saleor shipment preparation

Operators use `https://dashboard-dev.terrahorse.lt`. The embedded widget uses the
existing `https://dev.terrahorse.lt` origin and restricted shipment paths. It
can display saved destinations and read-only parcel checks. Booking, labels,
recovery mutations, and fulfillment remain disabled. Saleor owns shipment
state, and the existing Valkey stores app registration.

## Runtime and assets

The shipment role runs the same immutable ECR image as the storefront and
Product Editor. [Deploy or inspect it with Kamal](kamal-storefront.md). Its
private network provides access to Saleor and Valkey. The runtime trusts the
mounted Saleor CA and validates the configured HTTPS endpoint.

Cloudflare keeps routing the shipment app to port 3200 and its assets to port
3210. The local origin proxy forwards only the shipment asset prefix on port
3210, accepts GET and HEAD, and removes cookies and authorization headers.
Kamal selects the serving shipment container for both origins. The storefront
keeps its own `/_nuxt/` route. Deployment verifies the shipment version and
loads a JavaScript asset linked by the rendered page.

## Saleor setup

1. Provision the Saleor Model type with slug `terrahorse-shipment-work-v1` and
   name `TerraHorse shipment work`. Keep the existing type if it matches.
2. Put its observed `PageType` GraphQL ID in
   `/terrahorse/dev/ec2/SALEOR_SHIPMENT_PAGE_TYPE_ID`.
3. Install `https://dev.terrahorse.lt/api/shipment-operator/manifest` from the
   hosted Dashboard. The app requests `MANAGE_ORDERS` and `MANAGE_PAGES`.
   The widget requires staff `MANAGE_ORDERS`.
4. Open an existing dev order and verify the saved destination, packed parcel
   inputs, and disabled booking button. Use read-only checks.

`python3 scripts/shipment-assets-contract.py` validates the non-root Nginx
route and credential stripping using isolated Docker containers.
