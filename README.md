# Tokyo Zero

I founded and ran Tokyo Zero, an anime merchandise brand, from 2022 to 2026. This repo has its Astro website and the Terraform that runs it on AWS.

**Live:** [desiramirez.com/tokyo-zero](https://desiramirez.com/tokyo-zero/) · [Design process](https://desiramirez.com/tokyo-zero/process) · [Architecture](https://desiramirez.com/tokyo-zero/architecture)

- Static Astro site in a private S3 bucket behind CloudFront
- Automatic failover to a second bucket in another region
- Contact form on API Gateway and Lambda, with uptime checks and cost alerts
- Releases through GitHub Actions, with no stored AWS keys

## Layout

```
.
├── site/           Astro static site (frontend)
│   ├── src/pages/  routes: /, /work, /catalog, /process, /architecture,
│   │               /status, /insights, /contact
│   ├── src/layouts/ Base + Gryphline shells
│   └── public/     images, fonts, favicon, sample JSON for ops pages
├── infra/          Terraform for every AWS resource
│   ├── main.tf, s3.tf, cloudfront.tf, acm.tf, dns.tf, failover.tf
│   ├── contact.tf, synthetics.tf, digest.tf, analytics.tf, budget.tf
│   └── lambdas/{contact,digest,canary}
└── .github/workflows/
    ├── deploy.yml     Astro build → S3 sync (primary + DR) → CF invalidate
    └── terraform.yml  fmt / init / validate / plan on PR; apply on merge
```

## Running locally

```bash
cd site
npm install
npm run dev   # http://localhost:4321
```

The contact form points at an API Gateway endpoint by default. To point it
somewhere else:

```bash
cp .env.example .env
# edit PUBLIC_CONTACT_API
```

## Deploying

Push to `main`. Site and infrastructure changes deploy separately.

- **Site changes** (`site/**`): GitHub Actions runs `astro build`, syncs
  `dist/` to the primary + DR buckets, then invalidates CloudFront.
- **Infra changes** (`infra/**`): PRs get a `terraform plan`; merges to
  `main` run `terraform apply`.

Both workflows use AWS OIDC federation. There are no long-lived AWS keys
in the repo.

First-time setup lives in [`infra/README.md`](./infra/README.md).

### GitHub Actions secrets + variables

| Type     | Name                          |
|----------|-------------------------------|
| Secret   | `AWS_DEPLOY_ROLE_ARN`         |
| Secret   | `AWS_TF_ROLE_ARN`             |
| Secret   | `OWNER_EMAIL`                 |
| Secret   | `SES_SENDER`                  |
| Variable | `SITE_BUCKET`                 |
| Variable | `CLOUDFRONT_DISTRIBUTION_ID`  |
| Variable | `PUBLIC_CONTACT_API`          |

## License

Site code is MIT. Character illustration and brand assets are © dram; all
rights reserved.
