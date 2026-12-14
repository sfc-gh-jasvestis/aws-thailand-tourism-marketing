# Thailand Destination Marketing - Campaign Booking Integrity and Cancellation Risk

Booking monitoring for **40 fictional campaigns of a fictional Thai destination marketing agency**, run on five channels for five real destinations used as regions (Bangkok, Chiang Mai, Phuket, Krabi, Pattaya). Snowflake, optionally with AWS, takes the destination marketing team from a live booking issue to a 7-day booking-cancellation risk score per campaign, an alert email and an AI action memo.

## Architecture

The pipeline runs on **Snowflake** (Dynamic Tables, Snowflake ML, Cortex Search, Cortex Agent, Cortex AI_COMPLETE, SPCS) and, in the full build, also uses **AWS** (Amazon Data Firehose, S3, Bedrock Claude, QuickSight + Amazon Q). Trip booking events arrive in `RAW.LIVE_BOOKINGS`. Dynamic tables roll 90 days of campaign-day rows into trip bookings, booking value in THB, booking issues, cancelled bookings, late confirmations, clean booking rate and tracking audit compliance. Snowflake ML predicts which campaigns are likely to have a cancelled booking in the next 7 days, forecasts booking issues across the portfolio and flags unusual landing page bounce rates. A Cortex Agent answers with SQL and SOP citations, and an LLM drafts the destination marketing team's action memo.

Interactive diagrams (hover for object names): [Snowflake only](docs/architecture-snowflake.html) | [AWS + Snowflake](docs/architecture-aws.html). The app's Architecture & Data tab shows both, the current build first. Regenerate them with `python3 docs/build_architecture.py aws snowflake`.

```mermaid
flowchart LR
    subgraph AWS
      SIM[publish_bookings.py] --> FH[Amazon Data Firehose<br/>stream th-tourism-marketing-bookings]
      FH -->|batched JSON| S3[(Amazon S3<br/>bookings/ landing)]
      BR[Amazon Bedrock<br/>Claude Sonnet 4.5]
      QS[Amazon QuickSight<br/>dashboard + Q topic]
    end
    subgraph Snowflake
      S3 -->|SQS event| PIPE[Snowpipe AUTO_INGEST] --> LIVE[RAW.LIVE_BOOKINGS]
      GEN[02_raw_tables.sql<br/>seeded generator] --> RAW[RAW.CAMPAIGNS / CAMPAIGN_DAILY / COMPLIANCE_DOCUMENTS]
      RAW --> DT[CURATED dynamic tables]
      RAW --> ML[Snowflake ML<br/>CLASSIFICATION risk, FORECAST,<br/>ANOMALY_DETECTION]
      DT --> SV[Semantic view<br/>APP.CAMPAIGN_ANALYTICS]
      RAW --> CS[Cortex Search<br/>booking-issue SOPs]
      SV --> AG[Cortex Agent<br/>APP.CAMPAIGN_AGENT]
      CS --> AG
      LIVE --> AL[Alert APP.LIVE_BOOKING_ALERT<br/>+ email]
      UDF[APP.BEDROCK_GENERATE<br/>external access UDF]
      TK[Task graph: refresh, then rescore]
      APP[Next.js app on SPCS]
    end
    BR <--> UDF
    DT --> APP
    ML --> APP
    LIVE --> APP
    AG --> APP
    UDF --> APP
    DT --> QS
    ML --> QS
    LIVE --> QS
```

In the Snowflake-only build there is no AWS subgraph: `APP.SIMULATE_BOOKINGS` writes to `RAW.LIVE_BOOKINGS`, and the app calls Cortex `AI_COMPLETE` in place of the Bedrock UDF.

## Snowflake Capabilities

| Capability | Implementation |
|-----------|---------------|
| Dynamic Tables | `CURATED.KPI_SUMMARY`, `PERFORMANCE_SUMMARY`, `ISSUE_SUMMARY`, `TREND_ANALYSIS`, built from the RAW tables |
| Snowflake ML | CLASSIFICATION of 7-day booking-cancellation risk (`ML.CANCEL_RISK_SCORES`), a 14-day booking-issue FORECAST, and landing page bounce rate ANOMALY_DETECTION |
| Cortex Search | 14 synthetic booking-issue SOPs (one per channel and issue type) in `SEARCH.ISSUE_SOP_SEARCH` |
| Semantic View | `APP.CAMPAIGN_ANALYTICS` over campaigns, issue types, daily totals and risk |
| Cortex Agent | `APP.CAMPAIGN_AGENT`: Cortex Analyst over the semantic view, plus Cortex Search for SOP citations |
| Cortex AI | `AI_COMPLETE('claude-sonnet-4-5')` for grounded answers, and for the action memo in the Snowflake-only build |
| Alerts + Tasks | `APP.LIVE_BOOKING_ALERT` logs ISSUE events and sends email; task graph `TASK_REFRESH_CURATED`, then `TASK_RESCORE_RISK` |
| Snowpark Container Services | Next.js app `APP.TH_TOURISM_MARKETING_APP` with 6 tabs: Executive Cockpit, Predictive, Controls, Live Bookings, Ask AI, Architecture & Data |
| Snowpipe | `RAW.LIVE_BOOKINGS_PIPE` AUTO_INGEST from S3 (AWS build only) |

## AWS Services

These run only in the AWS + Snowflake build.

| Service | Role in Demo |
|---------|-------------|
| Amazon Data Firehose | Direct PUT Firehose stream `th-tourism-marketing-bookings` takes simulated trip booking events and writes them to S3 in batches |
| Amazon S3 | Landing bucket (`bookings/`); an event notification goes to the Snowpipe SQS queue |
| Amazon Bedrock | Claude Sonnet 4.5 drafts the action memo, called from Snowflake through an external-access UDF |
| Amazon QuickSight | DIRECT_QUERY campaign booking dashboard over Snowflake (daily booking issues, cancelled bookings by campaign, booking-cancellation risk) |
| Amazon Q | Natural-language questions over the QuickSight topic `th-tourism-marketing-topic` |
| AWS IAM | Least-privilege roles for S3, Firehose and Bedrock |

## Personas

Both personas are fictional.

| Persona | Role | Key Questions |
|---------|------|---------------|
| **Kanokwan Thepsiri** | Head of Destination Marketing | "How many trip bookings go through without an issue?" "Which issue types end in a cancelled booking most often?" |
| **Pakorn Wongsawat** | Campaign Performance Analyst | "Which campaigns need a tracking review this week, and what does the SOP say to do?" |

## Data

Every table is synthetic and HASH-seeded, so a rebuild reproduces it. The agency, its campaigns, partners and all names are fictional; the five destinations are real Thai cities used only as regions.

| Table | Rows | Description |
|-------|------|-------------|
| RAW.CAMPAIGNS | 40 | Campaigns in 5 Thai destinations and 5 channels (Short-video social, Search ads, OTA partner listing, Influencer collaboration, Email and CRM), with an operating risk tier |
| RAW.CAMPAIGN_DAILY | 3,600 | One row per campaign per day for 90 days: bookings, booking value (THB), booking issues, cancelled bookings, late confirmations, issue type, tracking audits, landing page bounce rate and enquiry response time |
| RAW.COMPLIANCE_DOCUMENTS | 40 | Required, on-file and pending partner and consent documents per campaign |
| SEARCH.ISSUE_DOCS | 14 | Synthetic booking-issue SOPs indexed for Cortex Search |
| RAW.LIVE_BOOKINGS | Grows during the demo | Live booking events from Firehose (AWS build) or `APP.SIMULATE_BOOKINGS` (Snowflake-only build) |
| ML.CANCEL_RISK_SCORES | 40 | 7-day booking-cancellation probability and risk band per campaign |

## Build Instructions

### Prerequisites
- Snowflake account with ACCOUNTADMIN access, and Cortex AI enabled (AI_COMPLETE, Search, Agent).
- An X-Small warehouse with auto-suspend at or below 120 s, and an existing SPCS compute pool.
- Python 3.11+, `snowflake-connector-python`, Node.js 22+, Docker and the `snow` CLI.
- App image: run `snow spcs image-registry login`, then build and push `th-tourism-marketing-app:v1` to the database's `APP.IMAGES` repository (see the header of `snowflake/07_deploy_app.sql`).
- AWS build only: `boto3`, AWS credentials for the target account (us-west-2) with Bedrock access, and QuickSight Enterprise.

### SPCS App
```
<DATABASE>.APP.TH_TOURISM_MARKETING_APP
```

### Tests
```bash
python -m pytest aws snowflake quicksight
python scripts/validate_contract.py
```

Both run offline with no credentials (`pip install pytest botocore snowflake-connector-python`); CI runs them on every push and pull request.

For a local run, put `SNOWFLAKE_ACCOUNT`, `SNOWFLAKE_USER`, `SNOWFLAKE_DATABASE`, `SNOWFLAKE_WAREHOUSE`, `SNOWFLAKE_AUTHENTICATOR=PROGRAMMATIC_ACCESS_TOKEN`, `SNOWFLAKE_TOKEN` and `DEMO_PLATFORM` in the environment, then run `npm --prefix app run build && npm --prefix app start`.

## Build Modes

The two modes run on one shared core and differ in three layers. The `DEMO_PLATFORM` value in the app SPCS spec selects the memo provider and the Live Bookings copy.

| Layer | Snowflake Only | Full AWS + Snowflake |
|---|---|---|
| Live bookings | `CALL APP.SIMULATE_BOOKINGS(n)` inserts simulated booking events into `RAW.LIVE_BOOKINGS`. This simulates a booking feed; it is not Snowpipe Streaming | `aws/publish_bookings.py` to Amazon Data Firehose, then S3, SQS and Snowpipe AUTO_INGEST |
| Action memo | Cortex `AI_COMPLETE('claude-sonnet-4-5')` | Amazon Bedrock Claude Sonnet 4.5 through `APP.BEDROCK_GENERATE` |
| BI and natural-language questions | The SPCS app is the dashboard; questions go to the Cortex Agent | Also a QuickSight dashboard and an Amazon Q topic |
| App setting | `DEMO_PLATFORM: snowflake` | `DEMO_PLATFORM: aws` |

### Snowflake Only

```bash
# 1. Core data and dynamic tables (guarded: new isolated database only)
python snowflake/run_core.py --database THAILAND_TOURISM_MARKETING_SNOWFLAKE --warehouse <XS_WAREHOUSE> --connection <CONNECTION> --apply
# 2. Native booking feed, ML, search, semantic view, agent, alert and task graph
python snowflake/run_intelligence.py --database THAILAND_TOURISM_MARKETING_SNOWFLAKE --platform snowflake --warehouse <XS_WAREHOUSE> --connection <CONNECTION> --alert-email you@example.com
# 3. App on SPCS with DEMO_PLATFORM=snowflake (push the image first)
python snowflake/run_intelligence.py --database THAILAND_TOURISM_MARKETING_SNOWFLAKE --platform snowflake --warehouse <XS_WAREHOUSE> --connection <CONNECTION> --alert-email you@example.com --files 07_deploy_app.sql --compute-pool <COMPUTE_POOL>
```

During the demo:
- Run `CALL APP.SIMULATE_BOOKINGS(20)` to add live booking events. For a continuous feed, run `ALTER TASK APP.TASK_SIMULATE_BOOKINGS RESUME`, and `SUSPEND` it afterwards.
- Run `EXECUTE ALERT APP.LIVE_BOOKING_ALERT` to raise the alert email.
- Run `EXECUTE TASK APP.TASK_REFRESH_CURATED` to refresh the curated tables and rescore risk.

Afterwards, drop the database or run `ALTER SERVICE APP.TH_TOURISM_MARKETING_APP SUSPEND`.

### Full AWS + Snowflake

```bash
# 1. Core data and dynamic tables (guarded: new isolated database only)
python snowflake/run_core.py --database THAILAND_TOURISM_MARKETING_AWS --warehouse <XS_WAREHOUSE> --connection <CONNECTION> --apply
# 2. AWS ingestion and Bedrock (dry run first, then --apply)
python aws/setup_aws.py --database THAILAND_TOURISM_MARKETING_AWS --account <AWS_ACCOUNT_ID> --connection <CONNECTION> --apply
# 3. ML, search, semantic view, agent, alert and task graph
python snowflake/run_intelligence.py --database THAILAND_TOURISM_MARKETING_AWS --platform aws --warehouse <XS_WAREHOUSE> --connection <CONNECTION> --alert-email you@example.com
# 4. App on SPCS with DEMO_PLATFORM=aws (push the image first)
python snowflake/run_intelligence.py --database THAILAND_TOURISM_MARKETING_AWS --platform aws --warehouse <XS_WAREHOUSE> --connection <CONNECTION> --alert-email you@example.com --files 07_deploy_app.sql --compute-pool <COMPUTE_POOL>
# 5. QuickSight dashboard and Q topic (needs an existing Snowflake data source)
python quicksight/build_dashboards.py --database THAILAND_TOURISM_MARKETING_AWS --account <AWS_ACCOUNT_ID> --principal-arn <QUICKSIGHT_USER_ARN> --data-source-arn <DATA_SOURCE_ARN> --prefix th-tourism-marketing --apply --update --with-topic
```

QuickSight objects must be shared with the QuickSight user who signs in (`--principal-arn`); otherwise the console shows nothing.

During the demo:
- Run `python aws/publish_bookings.py --count 20` to send live booking events. Firehose buffers for up to 60 seconds before writing to S3.
- Run `EXECUTE ALERT APP.LIVE_BOOKING_ALERT` to raise the alert email.
- Run `EXECUTE TASK APP.TASK_REFRESH_CURATED` to refresh the curated tables and rescore risk.


When you are done, `python aws/teardown_aws.py --database THAILAND_TOURISM_MARKETING_AWS --account <AWS_ACCOUNT_ID> --connection <CONNECTION> --apply` deletes the AWS resources plus the account-level Bedrock external-access and S3 storage integrations. The email integration `TH_TOURISM_MARKETING_EMAIL_INT` stays, because the Snowflake-only build uses it too.

## Business Impact

A Snowflake customer outcome in travel marketing:
- **Accor** (Snowflake customer): "a request to the data team isolating a specific segment ready for a campaign used to take three weeks — now the marketing teams can do it directly themselves in just a few days", and the story reports "85% faster data pulls for marketing requests" -- [Snowflake customer story: Accor](https://www.snowflake.com/en/customers/all-customers/case-study/accor/)

## Key Demo Numbers

All figures are synthetic and come from the seeded demo data. Forecast and anomaly figures can shift slightly with the build day.

- **40 campaigns** for 5 Thai destinations on 5 channels, 3,600 campaign-days over 90 days: **35,908 trip bookings** worth THB 1,060.9 M
- **Clean booking rate 98.20%**: **645 booking issues**, of which **184** ended as cancelled bookings (issue cancellation rate 28.5%), and **84 late confirmations**
- **Promo code rejected at checkout** causes the most cancelled bookings (61 of 195 issues); the 16 storm-related travel disruption issues (Phuket and Krabi) were all resolved without a cancellation
- Campaigns for **Pattaya** have the most cancelled bookings (64); Krabi has the fewest (21)
- **Booking-cancellation model**, out-of-time holdout: precision 0.37 and recall 0.37 at a 0.5 threshold, against a 0.19 base rate. 9 campaigns are high risk; the top one, CMP-0029, has a 7-day cancellation probability of 0.9475
- **14-day booking-issue forecast** with prediction intervals; **19 of 640** recent campaign-days flagged as landing page bounce rate anomalies
- **Tracking audit compliance 71.7%**; partner document coverage 66.4%, with 18 documents pending
- **14 SOPs** indexed in Cortex Search and cited by ID in agent answers

## License

Apache 2.0 — See [LICENSE](LICENSE) for details.

This is a personal demo project and is not an official Snowflake offering. It comes with no support or warranty. Industry metrics cited are from publicly available Snowflake customer stories; they represent reported outcomes and are not guarantees of results.
