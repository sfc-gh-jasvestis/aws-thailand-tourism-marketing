# Thailand Destination Campaign Bookings

**Thailand - Tourism Destination Marketing**
Use case: campaign booking integrity, cancellations, landing page bounce rates and partner document controls

> Booking monitoring for 40 fictional campaigns of a fictional Thai destination marketing agency, promoting Bangkok, Chiang Mai, Phuket, Krabi and Pattaya. The demo covers dynamic tables, a booking-cancellation classifier evaluated on a time-based holdout, a booking-issue forecast, landing page bounce rate anomaly detection, a Cortex Agent that cites SOPs, a live trip booking feed with an alert, and an SPCS app.

## Why Snowflake

- **Dynamic tables** turn campaign-day rows into trip bookings, booking issues, cancelled bookings, late confirmations and tracking audit compliance; `run_core.py` reconciles them against RAW on every build
- **Booking-cancellation classification** gives each campaign a next-7-day probability, evaluated on a time-based holdout
- **Booking-issue forecast** projects 14 days of portfolio-wide booking issues with prediction intervals, to plan booking support cover
- **Grounded AI**: the Cortex Agent (Analyst over a semantic view, Search over SOPs) shows the SQL it ran and the SOPs it cited
- **Live bookings**: a native simulator (Snowflake only) or a Firehose stream, S3 and Snowpipe (AWS build), feeding an alert and email

## What is built

| | |
|---|---|
| Dimension table | `RAW.CAMPAIGNS` (40 rows) |
| Fact table | `RAW.CAMPAIGN_DAILY` (3,600 campaign-days, 90 days) |
| Curated layer | `CURATED.KPI_SUMMARY`, `PERFORMANCE_SUMMARY`, `ISSUE_SUMMARY`, `TREND_ANALYSIS` |
| ML | `ML.CANCEL_RISK_SCORES`, `ML.CANCEL_RISK_HOLDOUT_METRICS`, `ML.ISSUE_FORECAST`, `ML.BOUNCE_RATE_ANOMALIES` |

Currency: THB. Destinations: Bangkok, Chiang Mai, Phuket, Krabi, Pattaya.
Channels: Short-video social, Search ads, OTA partner listing, Influencer collaboration, Email and CRM.

## KPI cards (live from `CURATED.KPI_SUMMARY`; no fallback values)

| Card | Value from the seeded data |
|---|---|
| Clean Booking Rate | 98.20% |
| Booking Issues Raised | 645 |
| Cancelled Bookings | 184 |
| Issue Cancellation Rate | 28.5% |
| Late Confirmations | 84 |
| Booking Value (THB M) | 1,061 |
| Bookings Made | 35,908 |
| Tracking Audit Compliance | 71.7% |
| Campaigns Monitored | 40 |
| Partner Document Coverage | 66.4% |
| Partner Documents Pending | 18 |

Values are synthetic. The data is HASH-seeded, so a rebuild reproduces them; dates are relative to the build day.

## Demo flow

1. Executive Cockpit: KPI cards, daily booking issues against cancelled bookings, issues and cancellations by issue type, and the campaign table
2. Predictive: holdout metrics, risk bands, the 14-day booking-issue forecast and landing page bounce rate anomalies
3. Controls: tracking audit compliance, partner document coverage and pending documents, tracking audit compliance against cancelled bookings, then the action memo
4. Live Bookings: run `CALL APP.SIMULATE_BOOKINGS(20)` (Snowflake only) or `python aws/publish_bookings.py --count 20` (AWS build), then `EXECUTE ALERT APP.LIVE_BOOKING_ALERT`, and show the alert log and email
5. Ask AI: the Cortex Agent answers metric questions through the semantic view, cites SOPs from Cortex Search and shows its SQL
6. QuickSight (AWS build): the same Snowflake tables through DIRECT_QUERY
7. Architecture: both builds side by side

## Talking points

- 98.20% of trip bookings go through without an issue. The 645 booking issues are where the booking support team spends its time, and 28.5% of them end as a cancelled booking.
- Promo codes rejected at checkout cause the most cancelled bookings (61 of 195 issues). The storm-related travel disruptions in Phuket and Krabi hit every campaign for that destination on one day and were all resolved.
- Pattaya campaigns have the most cancelled bookings (64); Krabi has the fewest (21).
- On a time-based holdout the risk model reaches precision 0.37 and recall 0.37 at 0.5, against a 0.19 base rate. Use it to decide which campaign gets a tracking review first, not as a verdict on a campaign.
- Storm-related travel disruptions are left out of model training because the campaign did not cause them.

## Business impact

Use only the sourced references in `README.md` (Business Impact).
