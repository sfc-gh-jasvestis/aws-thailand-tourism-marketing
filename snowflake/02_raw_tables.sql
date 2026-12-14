-- Synthetic campaign-day observations for a fictional Thai destination marketing agency.
-- A campaign is one fictional booking campaign for one Thai destination on one channel.
-- Nothing is seeded as a prediction. Randomness is HASH-seeded, so every rebuild
-- is reproducible: per-campaign cancellation propensity, tracking drift between
-- tracking-tag audits, missed audits, channel-weighted booking issue types,
-- issues resolved without cancellation, and two destination-wide storm disruptions.
USE DATABASE IDENTIFIER($DEMO_DB);
USE SCHEMA RAW;
USE WAREHOUSE IDENTIFIER($DEMO_WH);

CREATE TABLE RAW.CAMPAIGNS AS
WITH campaigns AS (
  SELECT ROW_NUMBER() OVER (ORDER BY SEQ4()) - 1 AS CAMPAIGN_INDEX
  FROM TABLE(GENERATOR(ROWCOUNT => 40))
), draws AS (
  SELECT CAMPAIGN_INDEX,
         MOD(ABS(HASH(CAMPAIGN_INDEX, 'thtmkt-age')), 1000000) / 1e6 AS U_AGE,
         MOD(ABS(HASH(CAMPAIGN_INDEX, 'thtmkt-rate')), 1000000) / 1e6 AS U_RATE,
         MOD(ABS(HASH(CAMPAIGN_INDEX, 'thtmkt-audit')), 1000000) / 1e6 AS U_AUDIT,
         MOD(ABS(HASH(CAMPAIGN_INDEX, 'thtmkt-discipline')), 1000000) / 1e6 AS U_DISCIPLINE,
         MOD(ABS(HASH(CAMPAIGN_INDEX, 'thtmkt-tier')), 1000000) / 1e6 AS U_TIER
  FROM campaigns
)
SELECT 'CMP-' || LPAD(CAMPAIGN_INDEX::VARCHAR, 4, '0') AS ID,
       'Synthetic campaign ' || LPAD(CAMPAIGN_INDEX::VARCHAR, 4, '0') AS NAME,
       -- 5 and 8 are coprime, so 40 campaigns cover every destination and channel slot once.
       CASE MOD(CAMPAIGN_INDEX, 5) WHEN 0 THEN 'Bangkok' WHEN 1 THEN 'Chiang Mai'
            WHEN 2 THEN 'Phuket' WHEN 3 THEN 'Krabi' ELSE 'Pattaya' END AS REGION,
       CASE MOD(CAMPAIGN_INDEX, 8) WHEN 0 THEN 'Short-video social' WHEN 1 THEN 'Short-video social'
            WHEN 2 THEN 'Short-video social' WHEN 3 THEN 'Search ads' WHEN 4 THEN 'Search ads'
            WHEN 5 THEN 'OTA partner listing' WHEN 6 THEN 'Influencer collaboration' ELSE 'Email and CRM' END AS CATEGORY,
       CAMPAIGN_INDEX,
       1 + FLOOR(U_TIER * 3) AS RISK_TIER,
       ROUND(1 + U_AGE * 51, 1) AS CAMPAIGN_AGE_WEEKS,
       -- Base daily probability of a cancelled booking 0.5%-3%; ~15% of campaigns are
       -- chronically weak (x3).
       (0.005 + U_RATE * 0.025) * IFF(U_RATE > 0.85, 3, 1) AS BASE_CANCEL_RATE,
       7 * (1 + FLOOR(U_AUDIT * 3)) AS TRACKING_AUDIT_INTERVAL_DAYS,
       0.5 + U_DISCIPLINE * 0.5 AS TRACKING_AUDIT_COMPLETION_PROB,
       'Active' AS STATUS
FROM draws;

CREATE TABLE RAW.CAMPAIGN_DAILY AS
WITH days AS (
  SELECT ROW_NUMBER() OVER (ORDER BY SEQ4()) - 1 AS DAY_INDEX
  FROM TABLE(GENERATOR(ROWCOUNT => 90))
), city_events AS (
  -- Two destination-wide storm disruptions; every campaign for the destination
  -- raises a booking issue that is resolved once ferries and flights run again.
  SELECT * FROM VALUES (31, 'Phuket'), (58, 'Krabi') AS o(DAY_INDEX, REGION)
), base AS (
  SELECT s.ID AS ENTITY_ID, s.CAMPAIGN_INDEX, s.CATEGORY, s.REGION, s.CAMPAIGN_AGE_WEEKS,
         s.BASE_CANCEL_RATE, s.TRACKING_AUDIT_INTERVAL_DAYS, s.TRACKING_AUDIT_COMPLETION_PROB,
         d.DAY_INDEX,
         DATEADD('day', d.DAY_INDEX - 89, CURRENT_DATE()) AS EVENT_DATE,
         MOD(d.DAY_INDEX + s.CAMPAIGN_INDEX * 3, s.TRACKING_AUDIT_INTERVAL_DAYS) AS DAYS_SINCE_AUDIT,
         MOD(ABS(HASH(s.ID, d.DAY_INDEX, 'thtmkt-cancel')), 1000000) / 1e6 AS U_CANCEL,
         MOD(ABS(HASH(s.ID, d.DAY_INDEX, 'thtmkt-detect')), 1000000) / 1e6 AS U_DETECT,
         MOD(ABS(HASH(s.ID, d.DAY_INDEX, 'thtmkt-resolve')), 1000000) / 1e6 AS U_RESOLVE,
         MOD(ABS(HASH(s.ID, d.DAY_INDEX, 'thtmkt-type')), 1000000) / 1e6 AS U_TYPE,
         MOD(ABS(HASH(s.ID, d.DAY_INDEX, 'thtmkt-done')), 1000000) / 1e6 AS U_DONE,
         MOD(ABS(HASH(s.ID, d.DAY_INDEX, 'thtmkt-volume')), 1000000) / 1e6 AS U_VOLUME,
         MOD(ABS(HASH(s.ID, d.DAY_INDEX, 'thtmkt-noise')), 1000000) / 1e6 AS U_NOISE,
         MOD(ABS(HASH(s.ID, d.DAY_INDEX, 'thtmkt-late')), 1000000) / 1e6 AS U_LATE,
         e.REGION IS NOT NULL AS CITY_EVENT
  FROM RAW.CAMPAIGNS s CROSS JOIN days d
  LEFT JOIN city_events e ON e.DAY_INDEX = d.DAY_INDEX AND e.REGION = s.REGION
), audit AS (
  SELECT *,
         IFF(DAYS_SINCE_AUDIT = 0, 1, 0) AS TRACKING_AUDIT_DUE,
         IFF(DAYS_SINCE_AUDIT = 0 AND U_DONE < TRACKING_AUDIT_COMPLETION_PROB, 1, 0) AS TRACKING_AUDIT_DONE,
         -- Tracking drift (broken tags, stale landing pages, outdated offers) rises
         -- between tracking audits; weak audit discipline carries it over.
         DAYS_SINCE_AUDIT / TRACKING_AUDIT_INTERVAL_DAYS + (1 - TRACKING_AUDIT_COMPLETION_PROB) AS DRIFT
  FROM base
), cancels AS (
  SELECT *,
         CASE WHEN U_CANCEL < LEAST(0.5, BASE_CANCEL_RATE * (0.4 + 1.6 * DRIFT) * (1 + 6 / (6 + CAMPAIGN_AGE_WEEKS))) / 4 THEN 2
              WHEN U_CANCEL < LEAST(0.5, BASE_CANCEL_RATE * (0.4 + 1.6 * DRIFT) * (1 + 6 / (6 + CAMPAIGN_AGE_WEEKS))) THEN 1
              ELSE 0 END AS CANCEL_RISK_COUNT
  FROM audit
)
, issues AS (
  SELECT *,
         -- About 80% of at-risk bookings raise an issue and end cancelled; the
         -- rest are confirmed late without an issue.
         IFF(CITY_EVENT, 0, IFF(U_DETECT < 0.8, CANCEL_RISK_COUNT, 0)) AS CANCELLED_COUNT,
         -- Issues resolved without cancellation: higher for partner-led channels.
         IFF(CITY_EVENT, 1, IFF(U_RESOLVE < CASE CATEGORY WHEN 'Influencer collaboration' THEN 0.18
                                                          WHEN 'Short-video social' THEN 0.13
                                                          WHEN 'OTA partner listing' THEN 0.15 ELSE 0.09 END, 1, 0)) AS RESOLVED_COUNT
  FROM cancels
), measured AS (
  SELECT *,
         CANCELLED_COUNT + RESOLVED_COUNT AS ISSUE_COUNT,
         CASE CATEGORY WHEN 'Short-video social' THEN 9 WHEN 'Search ads' THEN 12 WHEN 'OTA partner listing' THEN 14
                       WHEN 'Influencer collaboration' THEN 5 ELSE 7 END
           * (0.7 + 0.6 * U_VOLUME) * (1 + 0.5 * CANCEL_RISK_COUNT) AS BOOKING_RAW,
         CASE CATEGORY WHEN 'Short-video social' THEN 24000 WHEN 'Search ads' THEN 31000
                       WHEN 'OTA partner listing' THEN 27000 WHEN 'Influencer collaboration' THEN 38000 ELSE 45000 END
           * (0.85 + 0.3 * U_NOISE) AS AVG_PRICE_THB
  FROM issues
), counted AS (
  -- A booking issue always belongs to a booking made that day.
  SELECT *, GREATEST(ISSUE_COUNT, ROUND(BOOKING_RAW)) AS BOOKING_COUNT FROM measured
)
SELECT ENTITY_ID || '-' || TO_CHAR(EVENT_DATE, 'YYYYMMDD') AS EVENT_ID,
       ENTITY_ID, EVENT_DATE,
       BOOKING_COUNT,
       ROUND(BOOKING_COUNT * AVG_PRICE_THB, 0) AS BOOKING_VALUE_THB,
       ISSUE_COUNT, CANCELLED_COUNT,
       IFF(CANCELLED_COUNT > 0 AND U_LATE < 0.55, 1, 0) AS LATE_CONFIRMATION,
       CASE WHEN ISSUE_COUNT = 0 THEN 'None'
            WHEN CITY_EVENT THEN 'Storm-related travel disruption'
            WHEN CATEGORY = 'Short-video social' THEN IFF(U_TYPE < 0.5, 'Promo code rejected at checkout', IFF(U_TYPE < 0.8, 'Landing page price mismatch', 'Hotel allotment sold out'))
            WHEN CATEGORY = 'Search ads' THEN IFF(U_TYPE < 0.55, 'Payment authorisation failed', 'Landing page price mismatch')
            WHEN CATEGORY = 'OTA partner listing' THEN IFF(U_TYPE < 0.45, 'Hotel allotment sold out', IFF(U_TYPE < 0.8, 'Rate parity dispute', 'Payment authorisation failed'))
            WHEN CATEGORY = 'Influencer collaboration' THEN IFF(U_TYPE < 0.45, 'Promo code rejected at checkout', IFF(U_TYPE < 0.8, 'Tour operator capacity full', 'Hotel allotment sold out'))
            ELSE IFF(U_TYPE < 0.5, 'Package itinerary change', IFF(U_TYPE < 0.75, 'Payment authorisation failed', 'Tour operator capacity full')) END AS ISSUE_TYPE,
       TRACKING_AUDIT_DUE, TRACKING_AUDIT_DONE,
       ROUND(32 + 9 * DRIFT + 11 * CANCEL_RISK_COUNT + U_NOISE * 6, 2) AS BOUNCE_RATE_PCT,
       ROUND(1 + 2.5 * DRIFT + 3.5 * CANCEL_RISK_COUNT + U_NOISE * 1.2, 1) AS AVG_ENQUIRY_RESPONSE_HRS,
       CURRENT_TIMESTAMP() AS LOADED_AT
FROM counted;

-- Campaign partner and consent document coverage (snapshot).
CREATE TABLE RAW.COMPLIANCE_DOCUMENTS AS
SELECT ID AS ENTITY_ID,
       CASE CATEGORY WHEN 'Short-video social' THEN 'Creative usage licence'
                     WHEN 'Search ads' THEN 'Ad account verification record'
                     WHEN 'OTA partner listing' THEN 'Partner rate agreement'
                     WHEN 'Influencer collaboration' THEN 'Influencer disclosure agreement'
                     ELSE 'Marketing consent record' END AS DOC_TYPE,
       1 + MOD(ABS(HASH(ID, 'thtmkt-req')), 4) AS REQUIRED_QTY,
       MOD(ABS(HASH(ID, 'thtmkt-file')), 5) AS ON_FILE_QTY,
       IFF(MOD(ABS(HASH(ID, 'thtmkt-file')), 5) < 1 + MOD(ABS(HASH(ID, 'thtmkt-req')), 4),
           MOD(ABS(HASH(ID, 'thtmkt-pending')), 3), 0) AS PENDING_QTY,
       CURRENT_DATE() AS SNAPSHOT_DATE
FROM RAW.CAMPAIGNS;
