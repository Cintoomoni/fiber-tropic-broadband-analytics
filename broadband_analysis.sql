/*
==============================================================================
Project:     Fiber Broadband Network Quality & Complaint Analysis
Dataset:     Zenodo Record 10482897 (BROADBAND_USER_INFO.csv)
Database:    SQL server
Author:      Cintoomoni Hazarika
Date:        2026-12-24
Purpose:     Clean raw modem/CRM staging table into dbo.broadband_clean
             without modifying dbo.BROADBAND_USER_INFO.
==============================================================================
*/




----1. Building cleaned analytical table(raw table stays untouched)----


DROP table if EXISTS dbo.broadband_clean;


SELECT 
	Customer_ID,
	 
	-- Upgrade imported REAL (4-byte) to FLOAT (8-byte) to avoid rounding drift in KPIs----
	
	CAST(Latency AS FLOAT) 
		AS Latency,
	CAST(Jitter AS FLOAT) 
		AS Jitter,
	
	-- Raw Packet_Loss mixes '%'-suffixed strings (e.g., '0.16%') with plain '0'.
    -- Trim whitespace, strip '%', and use TRY_CAST so unexpected strings return NULL
    -- instead of failing the load. Values remain in percentage points (8.88 = 8.88%).
	
	TRY_CAST(REPLACE(LTRIM(RTRIM(Packet_Loss)), '%', '')AS FLOAT) 
			AS Packet_Loss_Pct,
	
	
	Channel2_quality,
	Channel5_quality,
	N_distant_devices,
	[CRM_Complaint?] AS CRM_Complaints,  -- Remove trailing '?' special character for cleaner SQL queries 
	
	
	
	-- Flag rows where all 3 network metrics are 0 (e.g., Customer_ID 26, 56).
    -- Kept instead of deleted so complaint records remain intact; exclude when averaging.
	
	CASE
		when Latency = 0
		and Jitter = 0
		and TRY_CAST(REPLACE(LTRIM(RTRIM(Packet_Loss)), '%', '')AS FLOAT) = 0
		
		THEN 1 ELSE 0
	END AS Is_Zero_Telemetry,
	
	
	-- Flag rows where either Wi-Fi band scores 0 (outside documented 1-5 scale,
    -- e.g., Customer_ID 3, 10) to avoid skewing average Wi-Fi quality scores.
	
	CASE
		WHEN Channel2_quality =0 OR Channel5_quality = 0
		THEN 1 ELSE 0
	END AS Has_zero_WiFi_Score

INTO dbo.broadband_clean
FROM dbo.BROADBAND_USER_INFO;

----Quick Preview(confirming table is readable after refresh)


SELECT TOP 20 *FROM dbo.broadband_clean;  

SELECT TOP 20 *FROM dbo.broadband_clean
ORDER BY Customer_ID


---- Fix floating-point display trails(e.g., 9.260000228881836, 3.559999942779541 --> 9.26, 3.55)
---- raw latency/jitter imported as 4-byte REAL, so casting to FLOAT exposed binary rounding 
---- artifacts. Verify no raw values  carry > 2 meaningful decimal places, then alter in
---- place to DECIMAL(10,2) without rebuilding the Table.

SELECT COUNT(*) AS row_beyond_2_decimals
FROM dbo.BROADBAND_USER_INFO
WHERE ABS(Latency - ROUND(Latency, 2)) > 0.0001
OR ABS(Jitter - ROUND(Jitter, 2)) > 0.0001;

ALTER TABLE dbo.broadband_clean 
ALTER COLUMN Latency DECIMAL (10,2) NULL;

ALTER TABLE dbo.broadband_clean 
ALTER COLUMN Jitter DECIMAL (10,2) NULL;

SELECT TOP 20 * FROM dbo.broadband_clean 
ORDER BY Customer_ID 

SELECT * FROM dbo.broadband_clean 




-- 2. Data-quality audit: row count, duplicates, nulls, flags, and complaint split
SELECT 
	COUNT(*) AS total_rows,
	COUNT(DISTINCT Customer_ID) AS unique_customer,
	SUM(CASE WHEN Customer_ID IS NULL OR Latency IS NULL OR Jitter IS NULL 
		OR Packet_Loss_Pct IS NULL 
		OR Channel2_quality IS NULL 
		OR Channel5_quality IS NULL
		OR N_distant_devices IS NULL
		OR CRM_Complaints IS NULL
		THEN 1 ELSE 0 END ) AS rows_with_any_null,
	SUM(CASE WHEN Packet_Loss_Pct IS NULL THEN 1 ELSE 0 END ) AS failed_packet_loss_cast,
	SUM(Is_Zero_Telemetry) AS zero_telemetry_rows,
	SUM(Has_zero_WiFi_Score) AS zero_wifi_rows,
	SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) AS complaint_rows,
	SUM(CASE WHEN CRM_Complaints = 0 THEN 1 ELSE 0 END) AS non_complaint_rows,
	ROUND(100.0 * SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) / NULLIF (COUNT(*), 0),2) AS complaint_rate_pct
FROM dbo.broadband_clean bc; 



-- 3. Baseline distribution (MIN/AVG/MAX + percentiles) on active telemetry rows.
--    Excludes Is_Zero_Telemetry = 1(34 placeholder/offline rows) so zeros do not 
--	  artificially lower latency, jitter, or packet_loss benchmarks.


WITH telemetry_pct AS (
	SELECT 
		Latency,
		Jitter,
		Packet_Loss_Pct,
		N_distant_devices,
		PERCENTILE_CONT(0.50) WITHIN GROUP (ORDER BY Latency)		  OVER () AS p50_latency,
		PERCENTILE_CONT(0.90) WITHIN GROUP (ORDER BY Latency)		  OVER () AS p90_latency,
		PERCENTILE_CONT(0.50) WITHIN GROUP (ORDER BY Jitter)		  OVER () AS p50_jitter,
		PERCENTILE_CONT(0.90) WITHIN GROUP (ORDER BY Jitter)		  OVER () AS p90_jitter,
		PERCENTILE_CONT(0.50) WITHIN GROUP (ORDER BY Packet_Loss_Pct) OVER () AS p50_packet_loss,
		PERCENTILE_CONT(0.90) WITHIN GROUP (ORDER BY Packet_loss_Pct) OVER () AS p90_packet_loss,
		PERCENTILE_CONT(0.95) WITHIN GROUp (ORDER BY Packet_loss_Pct) OVER () AS p95_packet_loss
	FROM dbo.broadband_clean
	WHERE  Is_Zero_Telemetry = 0
	)
	
	SELECT 
		COUNT(*)										AS  active_rows,
		MIN(Latency)									AS min_latency,
		CAST(AVG(Latency) AS DECIMAL(10,2))				AS avg_latency,
		CAST(MAX(p50_latency) AS DECIMAL(10,2))		    AS median_latency,
		CAST(MAX(p90_latency) AS DECIMAL(10,2))			AS p90_latency,
		MAX(Latency)									AS max_latency,
		MIN(Jitter)										AS min_jitter,
		CAST(AVG(Jitter) AS DECIMAL(10,2))				AS avg_jitter,
		CAST(MAX(p50_jitter) AS DECIMAL(10,2))			AS median_jitter,
		CAST(MAX(p90_jitter) AS DECIMAL(10,2))			AS p90_jitter,
		MAX(Jitter)										AS max_jitter,
		ROUND(AVG(Packet_Loss_Pct), 3)					AS avg_packet_loss,
		ROUND(MAX(p50_packet_loss), 3)					AS median_packet_loss,
		ROUND(MAX(p90_packet_loss), 3)					AS p90_packet_loss,
		ROUND(MAX(p95_packet_loss), 3)					AS p95_packet_loss,
		MAX(Packet_Loss_Pct)							AS max_packet_loss,
		MIN(N_distant_devices)							AS min_distant_devices,
		MAX(N_distant_devices)							AS max_distant_devices
FROM telemetry_pct;
		
		




-- 4. Complaint breakdown across data-quality flags (decides dashboard filter rules)
SELECT
    Is_Zero_Telemetry,
    Has_zero_WiFi_Score,
    COUNT(*) AS customer_count,
    SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) AS complaint_count,
    CAST(
        100.0 * SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) / NULLIF(COUNT(*), 0)
        AS DECIMAL(5, 2)
    ) AS complaint_rate_pct
FROM dbo.broadband_clean
GROUP BY Is_Zero_Telemetry, Has_zero_WiFi_Score
ORDER BY Is_Zero_Telemetry, Has_zero_WiFi_Score;






-- 5. Core business comparison: Complainants (1) vs. Non-Complainants (0)
--    Active telemetry rows only. Wi-Fi averages exclude 0 scores per band so
--    missing/disabled readings do not drag scores down. Integer columns are cast
--    to DECIMAL before AVG() to avoid SQL Server integer truncation.






-- 5a. Core comparison: Complainants (1) vs. Non-Complainants (0) on active lines
SELECT
    CRM_Complaints,
    COUNT(*) AS customer_count,
    CAST(AVG(Latency) AS DECIMAL(10, 2)) AS avg_latency,
    CAST(AVG(Jitter) AS DECIMAL(10, 2)) AS avg_jitter,
    ROUND(AVG(Packet_Loss_Pct), 3) AS avg_packet_loss_pct,
    CAST(AVG(CASE WHEN Channel2_quality > 0 THEN CAST(Channel2_quality AS DECIMAL(10, 2)) END) AS DECIMAL(10, 2)) AS avg_wifi_24_ghz,
    CAST(AVG(CASE WHEN Channel5_quality > 0 THEN CAST(Channel5_quality AS DECIMAL(10, 2)) END) AS DECIMAL(10, 2)) AS avg_wifi_5_ghz,
    CAST(AVG(CAST(N_distant_devices AS DECIMAL(10, 2))) AS DECIMAL(10, 2)) AS avg_distant_devices
FROM dbo.broadband_clean
WHERE Is_Zero_Telemetry = 0
GROUP BY CRM_Complaints
ORDER BY CRM_Complaints;





--  5b. Check which Wi-Fi band shows 0 on the 26 flagged zero-Wi-Fi rows
SELECT
    Is_Zero_Telemetry,
    CASE
        WHEN Channel2_quality = 0 AND Channel5_quality = 0 	THEN 'Both bands = 0'
        WHEN Channel2_quality = 0 							THEN '2.4 GHz only = 0'
        WHEN Channel5_quality = 0 							THEN '5 GHz only = 0'
    END AS zero_wifi_band,
    COUNT(*) AS customer_count,
    SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) AS complaint_count
FROM dbo.broadband_clean
WHERE Has_zero_WiFi_Score = 1
GROUP BY
    Is_Zero_Telemetry,
    CASE
        WHEN Channel2_quality = 0 AND Channel5_quality = 0 	THEN 'Both bands = 0'
        WHEN Channel2_quality = 0 							THEN '2.4 GHz only = 0'
        WHEN Channel5_quality = 0 							THEN '5 GHz only = 0'
    END
ORDER BY Is_Zero_Telemetry, zero_wifi_band;






-- 6a. Packet loss buckets (checks whether complaints jump at tiny loss or only severe spikes)
SELECT
    CASE
        WHEN Packet_Loss_Pct = 0    THEN '1. 0% (No loss)'
        WHEN Packet_Loss_Pct <= 0.1 THEN '2. >0% to 0.1%'
        WHEN Packet_Loss_Pct <= 1.0 THEN '3. >0.1% to 1.0%'
        WHEN Packet_Loss_Pct <= 5.0 THEN '4. >1.0% to 5.0%'
        ELSE                             '5. >5.0% (Severe)'
    END AS packet_loss_band,
    COUNT(*) AS customer_count,
    SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) AS complaint_count,
    CAST(
        100.0 * SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) / NULLIF(COUNT(*), 0)
        AS DECIMAL(5, 2)
    ) AS complaint_rate_pct
FROM dbo.broadband_clean
WHERE Is_Zero_Telemetry = 0
GROUP BY
    CASE
        WHEN Packet_Loss_Pct = 0    THEN '1. 0% (No loss)'
        WHEN Packet_Loss_Pct <= 0.1 THEN '2. >0% to 0.1%'
        WHEN Packet_Loss_Pct <= 1.0 THEN '3. >0.1% to 1.0%'
        WHEN Packet_Loss_Pct <= 5.0 THEN '4. >1.0% to 5.0%'
        ELSE                             '5. >5.0% (Severe)'
    END
ORDER BY packet_loss_band;





-- 6b. Complaint rate by 5 GHz Wi-Fi score (active telemetry rows)
SELECT
    Channel5_quality,
    COUNT(*) AS customer_count,
    SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) AS complaint_count,
    CAST(
        100.0 * SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) / NULLIF(COUNT(*), 0)
        AS DECIMAL(5, 2)
    ) AS complaint_rate_pct
FROM dbo.broadband_clean
WHERE Is_Zero_Telemetry = 0
GROUP BY Channel5_quality
ORDER BY Channel5_quality;





-- 6c. Complaint rate and average 5 GHz score by distant-device count
SELECT
    N_distant_devices,
    COUNT(*) AS customer_count,
    SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) AS complaint_count,
    CAST(
        100.0 * SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) / NULLIF(COUNT(*), 0)
        AS DECIMAL(5, 2)
    ) AS complaint_rate_pct,
    CAST(
        AVG(CASE WHEN Channel5_quality > 0 THEN CAST(Channel5_quality AS DECIMAL(10, 2)) END)
        AS DECIMAL(10, 2)
    ) AS avg_wifi_5_ghz
FROM dbo.broadband_clean
WHERE Is_Zero_Telemetry = 0
GROUP BY N_distant_devices
ORDER BY N_distant_devices;





-- 7a. Packet loss buckets (checks whether complaints spike at tiny loss or only high loss)
SELECT
    CASE
        WHEN Packet_Loss_Pct = 0    THEN '1. 0% (No loss)'
        WHEN Packet_Loss_Pct <= 0.1 THEN '2. >0% to 0.1%'
        WHEN Packet_Loss_Pct <= 1.0 THEN '3. >0.1% to 1.0%'
        WHEN Packet_Loss_Pct <= 5.0 THEN '4. >1.0% to 5.0%'
        ELSE                             '5. >5.0% (Severe)'
    END AS packet_loss_band,
    COUNT(*) AS customer_count,
    SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) AS complaint_count,
    CAST(
        100.0 * SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) / NULLIF(COUNT(*), 0)
        AS DECIMAL(5, 2)
    ) AS complaint_rate_pct
FROM dbo.broadband_clean
WHERE Is_Zero_Telemetry = 0
GROUP BY
    CASE
        WHEN Packet_Loss_Pct = 0    THEN '1. 0% (No loss)'
        WHEN Packet_Loss_Pct <= 0.1 THEN '2. >0% to 0.1%'
        WHEN Packet_Loss_Pct <= 1.0 THEN '3. >0.1% to 1.0%'
        WHEN Packet_Loss_Pct <= 5.0 THEN '4. >1.0% to 5.0%'
        ELSE                             '5. >5.0% (Severe)'
    END
ORDER BY packet_loss_band;





-- 7b. Complaint rate by 5 GHz Wi-Fi score (active telemetry rows)
SELECT
    Channel5_quality,
    COUNT(*) AS customer_count,
    SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) AS complaint_count,
    CAST(
        100.0 * SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) / NULLIF(COUNT(*), 0)
        AS DECIMAL(5, 2)
    ) AS complaint_rate_pct
FROM dbo.broadband_clean
WHERE Is_Zero_Telemetry = 0
GROUP BY Channel5_quality
ORDER BY Channel5_quality;




-- 7c. Complaint rate and average 5 GHz score by distant-device count
SELECT
    N_distant_devices,
    COUNT(*) AS customer_count,
    SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) AS complaint_count,
    CAST(
        100.0 * SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) / NULLIF(COUNT(*), 0)
        AS DECIMAL(5, 2)
    ) AS complaint_rate_pct,
    CAST(
        AVG(CASE WHEN Channel5_quality > 0 THEN CAST(Channel5_quality AS DECIMAL(10, 2)) END)
        AS DECIMAL(10, 2)
    ) AS avg_wifi_5_ghz
FROM dbo.broadband_clean
WHERE Is_Zero_Telemetry = 0
GROUP BY N_distant_devices
ORDER BY N_distant_devices;




-- 8a. Primary Risk-Driver Waterfall (mutually exclusive priority order)
--     Prevents double-counting customers who hit multiple flags simultaneously.
WITH risk_tagged AS (
    SELECT
        Customer_ID,
        CRM_Complaints,
        CASE
            WHEN Is_Zero_Telemetry = 1      THEN '1. Zero Telemetry (Outage Signal)'
            WHEN Has_zero_WiFi_Score = 1    THEN '2. Missing Wi-Fi (0 Score)'
            WHEN Packet_Loss_Pct > 1.0      THEN '3. Critical Packet Loss (>1.0%)'
            WHEN Channel5_quality IN (1, 2) THEN '4. Poor 5 GHz Wi-Fi (1-2)'
            WHEN Packet_Loss_Pct > 0.1      THEN '5. Elevated Packet Loss (>0.1%-1.0%)'
            WHEN N_distant_devices >= 7     THEN '6. High Distant Devices (7+)'
            ELSE                                 '7. Baseline (No Major Flag)'
        END AS primary_risk_tier
    FROM dbo.broadband_clean
)
SELECT
    primary_risk_tier,
    COUNT(*) AS customer_count,
    SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) AS complaint_count,
    CAST(
        100.0 * SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) / NULLIF(COUNT(*), 0)
        AS DECIMAL(5, 2)
    ) AS complaint_rate_pct,
    CAST(
        100.0 * SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END)
        / NULLIF(SUM(SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END)) OVER (), 0)
        AS DECIMAL(5, 2)
    ) AS share_of_all_complaints_pct
FROM risk_tagged
GROUP BY primary_risk_tier
ORDER BY primary_risk_tier;




-- 8b. Distant-device buckets (captures the 51 active rows with 9+ devices)
--     and checks overlap with average packet loss and 5 GHz score
WITH dev_banded AS (
    SELECT
        CRM_Complaints,
        Packet_Loss_Pct,
        Channel5_quality,
        CASE
            WHEN N_distant_devices <= 1 THEN '1. 0-1 devices'
            WHEN N_distant_devices <= 5 THEN '2. 2-5 devices'
            WHEN N_distant_devices = 6  THEN '3. 6 devices'
            WHEN N_distant_devices <= 8 THEN '4. 7-8 devices'
            ELSE                             '5. 9+ devices'
        END AS distant_device_band
    FROM dbo.broadband_clean
    WHERE Is_Zero_Telemetry = 0
)
SELECT
    distant_device_band,
    COUNT(*) AS customer_count,
    SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) AS complaint_count,
    CAST(
        100.0 * SUM(CASE WHEN CRM_Complaints = 1 THEN 1 ELSE 0 END) / NULLIF(COUNT(*), 0)
        AS DECIMAL(5, 2)
    ) AS complaint_rate_pct,
    ROUND(AVG(Packet_Loss_Pct), 3) AS avg_packet_loss_pct,
    CAST(
        AVG(CASE WHEN Channel5_quality > 0 THEN CAST(Channel5_quality AS DECIMAL(10, 2)) END)
        AS DECIMAL(10, 2)
    ) AS avg_wifi_5_ghz
FROM dev_banded
GROUP BY distant_device_band
ORDER BY distant_device_band;





-- 9a. Row-level analytical view for Tableau Public (all 2,042 customers)
CREATE OR ALTER VIEW dbo.vw_broadband_analytics AS
WITH base AS (
    SELECT
        Customer_ID,
        Latency,
        Jitter,
        Packet_Loss_Pct,
        Channel2_quality,
        Channel5_quality,
        N_distant_devices,
        CRM_Complaints,
        Is_Zero_Telemetry,
        Has_zero_WiFi_Score,
        CASE
            WHEN Is_Zero_Telemetry = 1      THEN '1. Zero Telemetry (Outage Signal)'
            WHEN Has_zero_WiFi_Score = 1    THEN '2. Missing Wi-Fi (0 Score)'
            WHEN Packet_Loss_Pct > 1.0      THEN '3. Critical Packet Loss (>1.0%)'
            WHEN Channel5_quality IN (1, 2) THEN '4. Poor 5 GHz Wi-Fi (1-2)'
            WHEN Packet_Loss_Pct > 0.1      THEN '5. Elevated Packet Loss (>0.1%-1.0%)'
            WHEN N_distant_devices >= 7     THEN '6. High Distant Devices (7+)'
            ELSE                                 '7. Baseline (No Major Flag)'
        END AS Primary_Risk_Tier
    FROM dbo.broadband_clean
)
SELECT
    Customer_ID,
    Latency,
    Jitter,
    Packet_Loss_Pct,
    Channel2_quality,
    Channel5_quality,
    N_distant_devices,
    CRM_Complaints,
    CASE WHEN CRM_Complaints = 1 THEN 'Complaint' ELSE 'No Complaint' END AS Complaint_Label,
    Is_Zero_Telemetry,
    Has_zero_WiFi_Score,

    -- Overall record health status (reconciles directly with Query 4)
    CASE
        WHEN Is_Zero_Telemetry = 1   THEN 'Zero Telemetry'
        WHEN Has_zero_WiFi_Score = 1 THEN 'Missing Wi-Fi Score'
        ELSE                              'Active & Valid'
    END AS Data_Status,

    -- Zero-Wi-Fi root-cause breakdown (reconciles with Query 6)
    CASE
        WHEN Channel2_quality = 0 AND Channel5_quality = 0 THEN 'Both Bands = 0'
        WHEN Channel2_quality = 0                          THEN '2.4 GHz Only = 0'
        WHEN Channel5_quality = 0                          THEN '5 GHz Only = 0'
        ELSE                                                    'Valid (1-5)'
    END AS Zero_WiFi_Band,

    -- Waterfall risk tier and executive severity roll-up
    Primary_Risk_Tier,
    CASE
        WHEN Primary_Risk_Tier LIKE '[1-4].%' THEN 'Critical (Tiers 1-4)'
        WHEN Primary_Risk_Tier LIKE '[5-6].%' THEN 'Elevated (Tiers 5-6)'
        ELSE                                       'Baseline (Tier 7)'
    END AS Risk_Severity_Group,

    -- Pre-labeled buckets (keep zero-telemetry rows out of active '0%' / '0' bins)
    CASE
        WHEN Is_Zero_Telemetry = 1  THEN '0. Zero Telemetry (Excluded)'
        WHEN Packet_Loss_Pct = 0    THEN '1. 0% (No loss)'
        WHEN Packet_Loss_Pct <= 0.1 THEN '2. >0% to 0.1%'
        WHEN Packet_Loss_Pct <= 1.0 THEN '3. >0.1% to 1.0%'
        WHEN Packet_Loss_Pct <= 5.0 THEN '4. >1.0% to 5.0%'
        ELSE                             '5. >5.0% (Severe)'
    END AS Packet_Loss_Band,
    CASE
        WHEN Is_Zero_Telemetry = 1      THEN '0. Zero Telemetry (Excluded)'
        WHEN Channel5_quality = 0       THEN '1. Missing / Disabled (0)'
        WHEN Channel5_quality IN (1, 2) THEN '2. Poor (1-2)'
        ELSE                                 '3. Adequate to Strong (3-5)'
    END AS WiFi_5GHz_Band,
    CASE
        WHEN Is_Zero_Telemetry = 1  THEN '0. Zero Telemetry (Excluded)'
        WHEN N_distant_devices <= 1 THEN '1. 0-1 devices'
        WHEN N_distant_devices <= 5 THEN '2. 2-5 devices'
        WHEN N_distant_devices = 6  THEN '3. 6 devices'
        WHEN N_distant_devices <= 8 THEN '4. 7-8 devices'
        ELSE                             '5. 9+ devices'
    END AS Distant_Device_Band,

    -- Independent overlap flags (for multi-factor filtering in Tableau)
    CASE WHEN Is_Zero_Telemetry = 0 AND Packet_Loss_Pct > 1.0 THEN 1 ELSE 0 END AS Flag_Critical_Loss,
    CASE WHEN Is_Zero_Telemetry = 0 AND Packet_Loss_Pct > 0.1 AND Packet_Loss_Pct <= 1.0 THEN 1 ELSE 0 END AS Flag_Elevated_Loss,
    CASE WHEN Is_Zero_Telemetry = 0 AND Channel5_quality IN (1, 2) THEN 1 ELSE 0 END AS Flag_Poor_5GHz,
    CASE WHEN Is_Zero_Telemetry = 0 AND N_distant_devices >= 7 THEN 1 ELSE 0 END AS Flag_High_Distant_Devices,

    -- Null-safe metric columns (AVG() in Tableau matches SQL Queries 3 & 5 automatically)
    CASE WHEN Is_Zero_Telemetry = 0 THEN Latency END AS Active_Latency_ms,
    CASE WHEN Is_Zero_Telemetry = 0 THEN Jitter END AS Active_Jitter_ms,
    CASE WHEN Is_Zero_Telemetry = 0 THEN Packet_Loss_Pct END AS Active_Packet_Loss_Pct,
    CASE WHEN Is_Zero_Telemetry = 0 AND Channel2_quality > 0 THEN CAST(Channel2_quality AS DECIMAL(10, 2)) END AS Valid_WiFi_24GHz,
    CASE WHEN Is_Zero_Telemetry = 0 AND Channel5_quality > 0 THEN CAST(Channel5_quality AS DECIMAL(10, 2)) END AS Valid_WiFi_5GHz,
    CASE WHEN Is_Zero_Telemetry = 0 THEN N_distant_devices END AS Active_Distant_Devices
FROM base;

-- 9b. Executive KPI summary view by Primary Risk Tier (7 rows)
CREATE OR ALTER VIEW dbo.vw_broadband_kpi_summary AS
SELECT
    Primary_Risk_Tier,
    Risk_Severity_Group,
    COUNT(*) AS customer_count,
    CAST(100.0 * COUNT(*) / NULLIF(SUM(COUNT(*)) OVER (), 0) AS DECIMAL(5, 2)) AS share_of_customers_pct,
    SUM(CRM_Complaints) AS complaint_count,
    CAST(100.0 * SUM(CRM_Complaints) / NULLIF(COUNT(*), 0) AS DECIMAL(5, 2)) AS complaint_rate_pct,
    CAST(
        100.0 * SUM(CRM_Complaints) / NULLIF(SUM(SUM(CRM_Complaints)) OVER (), 0)
        AS DECIMAL(5, 2)
    ) AS share_of_all_complaints_pct,
    CAST(AVG(Active_Latency_ms) AS DECIMAL(10, 2)) AS avg_active_latency_ms,
    CAST(AVG(Active_Jitter_ms) AS DECIMAL(10, 2)) AS avg_active_jitter_ms,
    ROUND(AVG(Active_Packet_Loss_Pct), 3) AS avg_active_packet_loss_pct,
    CAST(AVG(Valid_WiFi_5GHz) AS DECIMAL(10, 2)) AS avg_valid_wifi_5ghz,
    CAST(AVG(CAST(Active_Distant_Devices AS DECIMAL(10, 2))) AS DECIMAL(10, 2)) AS avg_active_distant_devices
FROM dbo.vw_broadband_analytics
GROUP BY Primary_Risk_Tier, Risk_Severity_Group;


-- 9c. Summary view check (expect 7 rows totaling 2,042 customers / 697 complaints)
SELECT *
FROM dbo.vw_broadband_kpi_summary
ORDER BY Primary_Risk_Tier;

-- Quick row-level reconciliation on the Tableau view (expect 2,042 total, 2,008 active)
SELECT
    COUNT(*) AS total_rows,
    COUNT(Active_Latency_ms) AS active_telemetry_rows,
    SUM(CRM_Complaints) AS total_complaints,
    CAST(100.0 * SUM(CRM_Complaints) / NULLIF(COUNT(*), 0) AS DECIMAL(5, 2)) AS overall_complaint_rate_pct
FROM dbo.vw_broadband_analytics;














































