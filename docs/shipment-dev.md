# Dev Saleor shipment preparation

Operators use `https://dashboard-dev.terrahorse.lt`. The embedded widget uses the
existing `https://dev.terrahorse.lt` origin and restricted shipment paths.
Staff can prepare eligible orders, book sandbox shipments and download test
labels. Saleor owns shipment state. Valkey stores app registration.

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
4. On an eligible paid test order, verify the saved destination, the packed parcel
   inputs and the **Sandbox** indicator. **Check preparation** is read-only.

## Tracking and fulfillment

1. Verify the store UUID against `store.id` on a sandbox shipping API shipment
   retrieved with the deployment's merchant credentials. Keep the mapping in
   private Terraform inputs, for example `aws/venipak.auto.tfvars`. Use the same
   input on each apply. Omitting a deployment turns off tracking for that deployment.

   ```hcl
   montonio_shipping_store_ids = {
     dev = "11111111-2222-4333-8444-555555555555" # replace with the verified UUID
   }
   ```

2. Review and apply the configuration. Only a selected shipment role receives
   `MONTONIO_SHIPPING_STORE_ID`. Existing hosts retain installed files, so
   [update the Kamal renderer](kamal-storefront.md#terrahorse-ec2-deployments-with-kamal)
   at `/etc/terrahorse/kamal/runtime-env.jq` and deploy via the release pipeline.
3. Check [Montonio's webhook list](https://docs.montonio.com/api/shipping-v2/reference#get-all-webhooks)
   before registering anything. Keep one subscription to `shipment.statusUpdated`
   for `https://dev.terrahorse.lt/api/shipment-operator/tracking` in the sandbox
   store. Never forward live events to this URL.
4. POST an empty JSON object to that URL. Expect HTTP 401 with
   `SHIPMENT_INVALID_NOTIFICATION` once the store is configured. HTTP 404 with
   `SHIPMENT_NOT_CONFIGURED` means the runtime still lacks its binding. Check
   `trackingStoreConfigured` in the shipment container's startup log.
5. On a saved test shipment, check **Sync tracking and fulfillment**. A label
   alone must leave the order unfulfilled. Sandbox carriers do not transport
   parcels. Verify real collection and duplicate delivery separately before launch.

`python3 scripts/shipment-assets-contract.py` validates the non-root Nginx
route and credential stripping using isolated Docker containers.
