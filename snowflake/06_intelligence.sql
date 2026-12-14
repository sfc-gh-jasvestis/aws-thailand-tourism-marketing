-- ============================================================================
-- 06_INTELLIGENCE.SQL - search, anomaly detection, semantic view, agent,
-- live-booking alert and on-demand refresh DAG.
-- Run with snowflake/run_intelligence.py (substitutes checked __DEMO_DB__ /
-- __DEMO_WH__ / __ALERT_EMAIL__). Requires 00-05, plus 08 (Snowflake only) or
-- aws/setup_aws.py (AWS build) for RAW.LIVE_BOOKINGS.
-- Alerts and tasks are created SUSPENDED; run them with EXECUTE ALERT / EXECUTE TASK.
-- ============================================================================
USE DATABASE __DEMO_DB__;
CREATE SCHEMA IF NOT EXISTS SEARCH;
CREATE SCHEMA IF NOT EXISTS APP;

-- ---------- Synthetic booking-issue knowledge base (clearly synthetic SOPs) ----------
CREATE OR REPLACE TABLE SEARCH.ISSUE_DOCS AS
WITH types AS (
  SELECT DISTINCT r.ISSUE_TYPE, a.CATEGORY
  FROM RAW.CAMPAIGN_DAILY r JOIN RAW.CAMPAIGNS a ON a.ID = r.ENTITY_ID
  WHERE r.CANCELLED_COUNT > 0
)
SELECT
  'SOP-' || LPAD(ROW_NUMBER() OVER (ORDER BY CATEGORY, ISSUE_TYPE)::VARCHAR, 3, '0') AS DOC_ID,
  'SOP' AS DOC_TYPE,
  CATEGORY,
  ISSUE_TYPE,
  CATEGORY || ' - ' || ISSUE_TYPE || ' booking issue handling' AS TITLE,
  'Synthetic demo SOP. Channel: ' || CATEGORY || '. Booking issue type: ' || ISSUE_TYPE || '. '
  || 'Step 1: log a booking case in the campaign booking tracker, notify the campaign owner, and hold the promotional allotment for that booking until a reviewer triages the case. '
  || 'Step 2: ' || CASE
       WHEN ISSUE_TYPE = 'Promo code rejected at checkout' THEN 'check the promo code rules and expiry date in the booking engine, reissue a working code to the traveller, and correct the creative or link that carried the old code within one working day.'
       WHEN ISSUE_TYPE = 'Landing page price mismatch' THEN 'compare the advertised price with the live landing page and booking engine, honour the advertised price where the campaign terms require it, and pause the ad set until the page is corrected.'
       WHEN ISSUE_TYPE = 'Payment authorisation failed' THEN 'ask the payment provider for the decline reason, offer the traveller a second payment method or a payment link, and hold the room or tour place for 24 hours while they retry.'
       WHEN ISSUE_TYPE = 'Hotel allotment sold out' THEN 'check remaining allotment with partner hotels in the same destination, offer an equivalent property or alternative dates at the campaign price, and confirm the change in writing.'
       WHEN ISSUE_TYPE = 'Rate parity dispute' THEN 'collect screenshots of the conflicting rates, raise the gap with the partner account manager, and align the campaign rate across channels before the next booking window opens.'
       WHEN ISSUE_TYPE = 'Tour operator capacity full' THEN 'ask the tour operator for the next available departure, offer the traveller a comparable tour or date, and update the campaign inventory so the sold-out departure is no longer promoted.'
       WHEN ISSUE_TYPE = 'Package itinerary change' THEN 'send the traveller the revised itinerary with the reason for the change, offer a free date change or refund under the package terms, and confirm the choice before travel.'
       ELSE 'review the issue against the campaign booking history and escalate to the destination marketing lead if the cause is unclear.'
     END
  || ' Step 3: keep the case open and schedule a campaign tracking review when, after triage, the campaign landing page bounce rate is above 50% or the average enquiry response time is above 4 hours. '
  || 'Step 4: close the case with the outcome; for a cancelled or late-confirmed booking, send the traveller an update and add the case to the weekly campaign booking report.' AS CONTENT
FROM types;

CREATE OR REPLACE CORTEX SEARCH SERVICE SEARCH.ISSUE_SOP_SEARCH
  ON CONTENT
  ATTRIBUTES CATEGORY, ISSUE_TYPE
  WAREHOUSE = __DEMO_WH__
  TARGET_LAG = '7 days'
AS (SELECT DOC_ID, TITLE, CATEGORY, ISSUE_TYPE, CONTENT FROM SEARCH.ISSUE_DOCS);

-- ---------- Landing page bounce rate anomaly detection (train first 75 days, detect last 15) ----------
CREATE OR REPLACE VIEW ML.BOUNCE_RATE_SERIES AS
SELECT ENTITY_ID, EVENT_DATE::TIMESTAMP_NTZ AS TS, BOUNCE_RATE_PCT::FLOAT AS BOUNCE_RATE
FROM RAW.CAMPAIGN_DAILY;
CREATE OR REPLACE VIEW ML.BOUNCE_RATE_TRAIN AS
SELECT * FROM ML.BOUNCE_RATE_SERIES WHERE TS < (SELECT DATEADD(day, -15, MAX(TS)) FROM ML.BOUNCE_RATE_SERIES);
CREATE OR REPLACE VIEW ML.BOUNCE_RATE_DETECT AS
SELECT * FROM ML.BOUNCE_RATE_SERIES WHERE TS >= (SELECT DATEADD(day, -15, MAX(TS)) FROM ML.BOUNCE_RATE_SERIES);

CREATE OR REPLACE SNOWFLAKE.ML.ANOMALY_DETECTION ML.BOUNCE_RATE_ANOMALY_MODEL(
  INPUT_DATA => SYSTEM$REFERENCE('VIEW', 'ML.BOUNCE_RATE_TRAIN'),
  SERIES_COLNAME => 'ENTITY_ID', TIMESTAMP_COLNAME => 'TS', TARGET_COLNAME => 'BOUNCE_RATE',
  LABEL_COLNAME => '');

CREATE OR REPLACE TABLE ML.BOUNCE_RATE_ANOMALIES AS
SELECT SERIES::VARCHAR AS ENTITY_ID, TS::DATE AS EVENT_DATE, Y AS BOUNCE_RATE, FORECAST AS EXPECTED,
       LOWER_BOUND, UPPER_BOUND, IS_ANOMALY, PERCENTILE
FROM TABLE(ML.BOUNCE_RATE_ANOMALY_MODEL!DETECT_ANOMALIES(
  INPUT_DATA => SYSTEM$REFERENCE('VIEW', 'ML.BOUNCE_RATE_DETECT'),
  SERIES_COLNAME => 'ENTITY_ID', TIMESTAMP_COLNAME => 'TS', TARGET_COLNAME => 'BOUNCE_RATE'));

-- ---------- Semantic view ----------
CREATE OR REPLACE SEMANTIC VIEW APP.CAMPAIGN_ANALYTICS
  TABLES (
    campaigns AS CURATED.PERFORMANCE_SUMMARY PRIMARY KEY (ENTITY_ID)
      WITH SYNONYMS = ('entities', 'booking campaigns', 'marketing campaigns')
      COMMENT = 'One row per campaign (destination and channel), 90-day totals',
    risk AS ML.CANCEL_RISK_SCORES PRIMARY KEY (ENTITY_ID)
      COMMENT = 'Latest next-7-day booking-cancellation probability per campaign',
    issues AS CURATED.ISSUE_SUMMARY PRIMARY KEY (ISSUE_TYPE)
      COMMENT = 'Booking issues, cancelled bookings and late confirmations by issue type, 90 days',
    daily AS CURATED.TREND_ANALYSIS PRIMARY KEY (METRIC_DATE)
      COMMENT = 'Campaign portfolio totals per day'
  )
  RELATIONSHIPS (risk_campaign AS risk (ENTITY_ID) REFERENCES campaigns)
  FACTS (
    campaigns.issues_f AS ISSUE_COUNT,
    campaigns.cancelled_f AS CANCELLED_COUNT,
    campaigns.late_f AS LATE_CONFIRMATION_COUNT,
    campaigns.bookings_f AS BOOKING_COUNT,
    campaigns.value_f AS BOOKING_VALUE_THB,
    campaigns.audit_due_f AS TRACKING_AUDIT_DUE,
    campaigns.audit_done_f AS TRACKING_AUDIT_DONE,
    risk.cancel_prob_f AS CANCEL_PROB_7D,
    issues.type_issues_f AS ISSUE_COUNT,
    issues.type_cancelled_f AS CANCELLED_COUNT,
    issues.type_late_f AS LATE_CONFIRMATION_COUNT,
    issues.type_value_f AS EXPOSED_VALUE_THB,
    daily.day_issues_f AS ISSUE_COUNT,
    daily.day_cancelled_f AS CANCELLED_COUNT,
    daily.day_value_f AS BOOKING_VALUE_THB
  )
  DIMENSIONS (
    campaigns.campaign_id AS ENTITY_ID WITH SYNONYMS = ('campaign', 'campaign id', 'entity', 'marketing campaign'),
    campaigns.campaign_name AS ENTITY_NAME,
    campaigns.destination AS REGION WITH SYNONYMS = ('destination', 'region', 'city')
      COMMENT = 'Thai destination promoted by the campaign',
    campaigns.category AS CATEGORY WITH SYNONYMS = ('channel', 'marketing channel', 'category'),
    campaigns.risk_tier AS RISK_TIER COMMENT = 'Campaign operating risk tier 1 (low) to 3 (high)',
    risk.risk_band AS RISK_BAND COMMENT = 'High >= 0.5, Medium >= 0.25, else Low',
    risk.scored_as_of AS SCORED_AS_OF,
    issues.issue_type AS ISSUE_TYPE WITH SYNONYMS = ('issue', 'booking issue type', 'issue reason'),
    daily.metric_date AS METRIC_DATE
  )
  METRICS (
    campaigns.campaign_count AS COUNT(campaigns.campaign_id) WITH SYNONYMS = ('number of campaigns', 'number of entities', 'how many campaigns'),
    campaigns.clean_booking_rate_pct AS 100 * (SUM(campaigns.bookings_f) - SUM(campaigns.issues_f)) / NULLIF(SUM(campaigns.bookings_f), 0)
      WITH SYNONYMS = ('clean booking rate', 'issue-free booking rate')
      COMMENT = 'Bookings without an issue / bookings made',
    campaigns.issue_cancellation_pct AS 100 * SUM(campaigns.cancelled_f) / NULLIF(SUM(campaigns.issues_f), 0)
      COMMENT = 'Cancelled bookings / booking issues raised',
    campaigns.issues_raised AS SUM(campaigns.issues_f) WITH SYNONYMS = ('booking issues', 'booking problems'),
    campaigns.cancelled_bookings_total AS SUM(campaigns.cancelled_f) WITH SYNONYMS = ('cancellations', 'cancelled', 'lost bookings'),
    campaigns.late_confirmations AS SUM(campaigns.late_f) WITH SYNONYMS = ('slow confirmations', 'late booking confirmations'),
    campaigns.bookings_made AS SUM(campaigns.bookings_f) WITH SYNONYMS = ('bookings', 'trip bookings', 'booking volume'),
    campaigns.total_booking_value_thb AS SUM(campaigns.value_f) WITH SYNONYMS = ('booking value', 'campaign revenue', 'bookings in THB'),
    campaigns.tracking_audit_compliance_pct AS 100 * SUM(campaigns.audit_done_f) / NULLIF(SUM(campaigns.audit_due_f), 0)
      COMMENT = 'Tracking audits completed / tracking audits due',
    risk.avg_cancel_prob AS AVG(risk.cancel_prob_f),
    issues.type_issues AS SUM(issues.type_issues_f),
    issues.type_cancelled AS SUM(issues.type_cancelled_f),
    issues.type_late AS SUM(issues.type_late_f),
    issues.type_cancel_share_pct AS 100 * SUM(issues.type_cancelled_f) / NULLIF(SUM(issues.type_issues_f), 0),
    daily.daily_issues AS SUM(daily.day_issues_f),
    daily.daily_cancelled AS SUM(daily.day_cancelled_f),
    daily.daily_booking_value_thb AS SUM(daily.day_value_f)
  )
  COMMENT = 'Synthetic Thailand destination campaign booking analytics (demo)';

-- ---------- Cortex Agent ----------
CREATE OR REPLACE AGENT APP.CAMPAIGN_AGENT
  COMMENT = 'Campaign booking assistant over a synthetic Thai destination campaign portfolio'
  FROM SPECIFICATION
$$
models:
  orchestration: claude-sonnet-4-5
instructions:
  response: "Answer only from tool results. State that data is synthetic. Give campaign IDs and numbers with units (THB, %)."
  orchestration: "Use campaign_analyst for bookings, booking value in THB, booking issues, cancelled bookings, late confirmations, clean booking rate, tracking audit compliance, campaigns, destinations, channels, issue types and cancellation risk. Use sop_search for booking-issue handling procedures."
tools:
  - tool_spec:
      type: cortex_analyst_text_to_sql
      name: campaign_analyst
      description: "Bookings made, booking value in THB, booking issues, cancelled bookings, late confirmations, clean booking rate, tracking audit compliance, issue types and booking-cancellation risk scores by campaign, destination and channel"
  - tool_spec:
      type: cortex_search
      name: sop_search
      description: "Synthetic booking-issue handling SOPs by channel and issue type"
tool_resources:
  campaign_analyst:
    semantic_view: __DEMO_DB__.APP.CAMPAIGN_ANALYTICS
    execution_environment:
      type: warehouse
      warehouse: __DEMO_WH__
  sop_search:
    name: __DEMO_DB__.SEARCH.ISSUE_SOP_SEARCH
    max_results: 3
    id_column: DOC_ID
    title_column: TITLE
$$;

-- ---------- Live-booking alert ----------
CREATE TABLE IF NOT EXISTS APP.ALERT_LOG (
  ALERTED_AT TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP(), CAMPAIGN_ID VARCHAR,
  EVENT_TS TIMESTAMP_NTZ, AMOUNT_THB FLOAT, RESPONSE_MINUTES FLOAT, SOP_HINT VARCHAR);

CREATE OR REPLACE NOTIFICATION INTEGRATION TH_TOURISM_MARKETING_EMAIL_INT
  TYPE = EMAIL ENABLED = TRUE ALLOWED_RECIPIENTS = ('__ALERT_EMAIL__');

CREATE OR REPLACE PROCEDURE APP.LOG_LIVE_ALERTS()
RETURNS NUMBER
LANGUAGE SQL
EXECUTE AS OWNER
AS
$$
DECLARE
  n NUMBER;
BEGIN
  INSERT INTO APP.ALERT_LOG (CAMPAIGN_ID, EVENT_TS, AMOUNT_THB, RESPONSE_MINUTES, SOP_HINT)
    SELECT p.CAMPAIGN_ID, p.EVENT_TS, p.AMOUNT_THB, p.RESPONSE_MINUTES,
           'Check ' || r.CATEGORY || ' booking-issue SOPs; current risk band ' || COALESCE(s.RISK_BAND, 'n/a')
    FROM RAW.LIVE_BOOKINGS p
    JOIN RAW.CAMPAIGNS r ON r.ID = p.CAMPAIGN_ID
    LEFT JOIN ML.CANCEL_RISK_SCORES s ON s.ENTITY_ID = p.CAMPAIGN_ID
    WHERE p.STATUS = 'ISSUE'
      AND NOT EXISTS (SELECT 1 FROM APP.ALERT_LOG l WHERE l.CAMPAIGN_ID = p.CAMPAIGN_ID AND l.EVENT_TS = p.EVENT_TS);
  n := SQLROWCOUNT;
  IF (n > 0) THEN
    CALL SYSTEM$SEND_EMAIL('TH_TOURISM_MARKETING_EMAIL_INT', '__ALERT_EMAIL__',
      '[Demo] Booking issue alert',
      'New live booking issues logged in APP.ALERT_LOG: ' || :n || '. Data is synthetic.');
  END IF;
  RETURN n;
END;
$$;

CREATE OR REPLACE ALERT APP.LIVE_BOOKING_ALERT
  WAREHOUSE = __DEMO_WH__
  SCHEDULE = '5 MINUTE'
  IF (EXISTS (
    SELECT 1 FROM RAW.LIVE_BOOKINGS p
    WHERE p.STATUS = 'ISSUE'
      AND NOT EXISTS (SELECT 1 FROM APP.ALERT_LOG l WHERE l.CAMPAIGN_ID = p.CAMPAIGN_ID AND l.EVENT_TS = p.EVENT_TS)))
  THEN CALL APP.LOG_LIVE_ALERTS();

-- ---------- On-demand refresh DAG (suspended; run with EXECUTE TASK APP.TASK_REFRESH_CURATED) ----------
CREATE OR REPLACE PROCEDURE APP.REFRESH_CURATED()
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS OWNER
AS
$$
BEGIN
  ALTER DYNAMIC TABLE CURATED.PERFORMANCE_SUMMARY REFRESH;
  ALTER DYNAMIC TABLE CURATED.TREND_ANALYSIS REFRESH;
  ALTER DYNAMIC TABLE CURATED.ISSUE_SUMMARY REFRESH;
  ALTER DYNAMIC TABLE CURATED.KPI_SUMMARY REFRESH;
  RETURN 'refreshed';
END;
$$;

CREATE OR REPLACE TASK APP.TASK_REFRESH_CURATED
  WAREHOUSE = __DEMO_WH__
AS
  CALL APP.REFRESH_CURATED();

CREATE OR REPLACE TASK APP.TASK_RESCORE_RISK
  WAREHOUSE = __DEMO_WH__
  AFTER APP.TASK_REFRESH_CURATED
AS
  CREATE OR REPLACE TABLE ML.CANCEL_RISK_SCORES COPY GRANTS AS
  WITH latest AS (
    SELECT * FROM ML.CANCEL_FEATURES QUALIFY ROW_NUMBER() OVER (PARTITION BY ENTITY_ID ORDER BY EVENT_DATE DESC) = 1
  ), p AS (
    SELECT ENTITY_ID, EVENT_DATE,
           ML.CANCEL_RISK_MODEL!PREDICT(INPUT_DATA => OBJECT_CONSTRUCT(
             'CATEGORY', CATEGORY, 'RISK_TIER', RISK_TIER, 'CAMPAIGN_AGE_WEEKS', CAMPAIGN_AGE_WEEKS,
             'BOUNCE_RATE_PCT', BOUNCE_RATE_PCT, 'AVG_ENQUIRY_RESPONSE_HRS', AVG_ENQUIRY_RESPONSE_HRS,
             'BOUNCE_RATE_7D', BOUNCE_RATE_7D, 'CANCELLED_30D', CANCELLED_30D)) AS PRED
    FROM latest
  )
  SELECT ENTITY_ID, EVENT_DATE AS SCORED_AS_OF, ROUND(PRED:probability:CANCEL::FLOAT, 4) AS CANCEL_PROB_7D,
         CASE WHEN PRED:probability:CANCEL::FLOAT >= 0.5 THEN 'High'
              WHEN PRED:probability:CANCEL::FLOAT >= 0.25 THEN 'Medium' ELSE 'Low' END AS RISK_BAND,
         CURRENT_TIMESTAMP() AS SCORED_AT
  FROM p;
