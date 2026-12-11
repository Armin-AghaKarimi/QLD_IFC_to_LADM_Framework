/*
===============================================================================
Queensland IFC-to-LADM PostgreSQL/PostGIS Query Suite
===============================================================================
Schema: qld_ladm
Example BA unit: LOT309
Spatial reference used by the importer: EPSG:7856 (metres)

All statements are read-only and may be pasted individually into the Streamlit
SQL workspace. Replace the values in each params CTE as required.

Queries 24-26 use PostGIS 3.5+ SFCGAL functions (CG_*). Install postgis_sfcgal before running these queries. For large pairwise 3D analyses, filter by a
specific BA unit, storey, or model before running.
===============================================================================
*/


-- ============================================================================
-- A. DATABASE AND IMPORT OVERVIEW
-- ============================================================================

-- 1. Core dashboard: active LADM records and IFC provenance.
SELECT
    (SELECT COUNT(*) FROM qld_ladm.ifc_model) AS imported_ifc_models,
    (SELECT COUNT(*) FROM qld_ladm.qld_la_spatial_unit
      WHERE end_lifespan_version IS NULL) AS active_spatial_units,
    (SELECT COUNT(*) FROM qld_ladm.qld_la_ba_unit
      WHERE end_lifespan_version IS NULL) AS active_ba_units,
    (SELECT COUNT(*) FROM qld_ladm.qld_la_party
      WHERE end_lifespan_version IS NULL) AS active_parties,
    (SELECT COUNT(*) FROM qld_ladm.qld_la_rrr
      WHERE end_lifespan_version IS NULL) AS active_rrrs,
    (SELECT COUNT(*) FROM qld_ladm.qld_la_rrr_right rr
      JOIN qld_ladm.qld_la_rrr r ON r.rrr_id = rr.rrr_id
      WHERE r.end_lifespan_version IS NULL
        AND rr.right_type_code = 'Ownership') AS active_ownership_rights;


-- 2. Imported IFC files, schemas, projects, and mapping totals.
SELECT
    im.ifc_model_id,
    im.filename,
    im.ifc_schema,
    im.project_global_id,
    im.imported_at,
    COUNT(DISTINCT ism.ifc_space_global_id) AS mapped_ifc_spaces,
    COUNT(DISTINCT ism.spatial_unit_id) AS mapped_ladm_spatial_units,
    COUNT(*) FILTER (WHERE ism.mapping_status = 'candidate') AS candidate_mappings,
    COUNT(*) FILTER (WHERE ism.mapping_status = 'validated') AS validated_mappings,
    COUNT(*) FILTER (WHERE ism.mapping_status = 'rejected') AS rejected_mappings
FROM qld_ladm.ifc_model AS im
LEFT JOIN qld_ladm.ifc_space_mapping AS ism
  ON ism.ifc_model_id = im.ifc_model_id
GROUP BY
    im.ifc_model_id,
    im.filename,
    im.ifc_schema,
    im.project_global_id,
    im.imported_at
ORDER BY im.imported_at DESC;


-- 3. Record counts for all schema tables, using the schema-provided view.
SELECT table_name, count AS record_count
FROM qld_ladm.vw_table_record_counts
ORDER BY record_count DESC, table_name;


-- ============================================================================
-- B. BAUNIT, SPATIAL UNIT, PARTY, AND RRR QUERIES
-- ============================================================================

-- 4. BAUnit portfolio: linked spaces, ownerships, owners, shares, and area.
WITH space_summary AS (
    SELECT
        j.ba_unit_id,
        COUNT(DISTINCT su.spatial_unit_id) AS spatial_unit_count,
        STRING_AGG(DISTINCT su.label, ', ' ORDER BY su.label) AS spatial_units,
        SUM(su.area_m2) AS summed_recorded_space_area_m2
    FROM qld_ladm.junc_ba_unit_spatial_unit AS j
    JOIN qld_ladm.qld_la_spatial_unit AS su
      ON su.spatial_unit_id = j.spatial_unit_id
    WHERE su.end_lifespan_version IS NULL
    GROUP BY j.ba_unit_id
), ownership_summary AS (
    SELECT
        r.ba_unit_id,
        COUNT(DISTINCT r.rrr_id) AS ownership_rrr_count,
        STRING_AGG(DISTINCT p.name, ', ' ORDER BY p.name) AS owners,
        SUM(r.share_value) FILTER (WHERE r.share_check IS TRUE)
            AS checked_ownership_share_sum
    FROM qld_ladm.qld_la_rrr AS r
    JOIN qld_ladm.qld_la_rrr_right AS rr
      ON rr.rrr_id = r.rrr_id
     AND rr.right_type_code = 'Ownership'
    LEFT JOIN qld_ladm.qld_la_party AS p
      ON p.party_id = r.party_id
    WHERE r.end_lifespan_version IS NULL
    GROUP BY r.ba_unit_id
)
SELECT
    bu.uid,
    bu.name AS ba_unit_name,
    bu.ba_unit_type_code,
    COALESCE(ss.spatial_unit_count, 0) AS spatial_unit_count,
    ss.spatial_units,
    COALESCE(os.ownership_rrr_count, 0) AS ownership_rrr_count,
    os.owners,
    os.checked_ownership_share_sum,
    ROUND(ss.summed_recorded_space_area_m2::numeric, 3)
        AS summed_recorded_space_area_m2
FROM qld_ladm.qld_la_ba_unit AS bu
LEFT JOIN space_summary AS ss
  ON ss.ba_unit_id = bu.ba_unit_id
LEFT JOIN ownership_summary AS os
  ON os.ba_unit_id = bu.ba_unit_id
WHERE bu.end_lifespan_version IS NULL
ORDER BY bu.ba_unit_type_code, bu.name;

-- 5. Complete legal-spatial profile of one BAUnit as nested JSON.
WITH params AS (
    SELECT 'LOT309'::text AS ba_unit_name
), selected_ba AS (
    SELECT bu.*
    FROM qld_ladm.qld_la_ba_unit AS bu
    CROSS JOIN params
    WHERE bu.end_lifespan_version IS NULL
      AND UPPER(bu.name) = UPPER(params.ba_unit_name)
)
SELECT
    bu.uid,
    bu.name,
    bu.ba_unit_type_code,
    bu.surveyed,
    bu.area_m2,
    bu.volume_m3,
    COALESCE(
        (
            SELECT jsonb_agg(
                jsonb_build_object(
                    'suid', su.suid,
                    'label', su.label,
                    'dimension', su.dimension_type_code,
                    'parcel_subtype', su.parcel_subtype_code,
                    'area_m2', su.area_m2,
                    'volume_m3', su.volume_m3,
                    'geometry_type', ST_GeometryType(su.geom),
                    'srid', ST_SRID(su.geom)
                ) ORDER BY su.label
            )
            FROM qld_ladm.junc_ba_unit_spatial_unit AS j
            JOIN qld_ladm.qld_la_spatial_unit AS su
              ON su.spatial_unit_id = j.spatial_unit_id
            WHERE j.ba_unit_id = bu.ba_unit_id
              AND su.end_lifespan_version IS NULL
        ),
        '[]'::jsonb
    ) AS spatial_units,
    COALESCE(
        (
            SELECT jsonb_agg(
                jsonb_build_object(
                    'rid', r.rid,
                    'kind', r.rrr_kind,
                    'type', COALESCE(
                        rr.right_type_code,
                        rs.restriction_type_code,
                        rp.responsibility_type_code
                    ),
                    'party_pid', p.pid,
                    'party_name', p.name,
                    'share', r.share_value,
                    'time_spec', r.time_spec,
                    'description', r.description
                ) ORDER BY r.rrr_kind, r.rid
            )
            FROM qld_ladm.qld_la_rrr AS r
            LEFT JOIN qld_ladm.qld_la_rrr_right AS rr
              ON rr.rrr_id = r.rrr_id
            LEFT JOIN qld_ladm.qld_la_rrr_restriction AS rs
              ON rs.rrr_id = r.rrr_id
            LEFT JOIN qld_ladm.qld_la_rrr_responsibility AS rp
              ON rp.rrr_id = r.rrr_id
            LEFT JOIN qld_ladm.qld_la_party AS p
              ON p.party_id = r.party_id
            WHERE r.ba_unit_id = bu.ba_unit_id
              AND r.end_lifespan_version IS NULL
        ),
        '[]'::jsonb
    ) AS rrrs
FROM selected_ba AS bu;


-- 6. BAUnits containing more than one IfcSpace-derived spatial unit.
SELECT
    bu.uid,
    bu.name,
    bu.ba_unit_type_code,
    COUNT(*) AS spatial_unit_count,
    STRING_AGG(su.label, ', ' ORDER BY su.label) AS spatial_unit_labels
FROM qld_ladm.qld_la_ba_unit AS bu
JOIN qld_ladm.junc_ba_unit_spatial_unit AS j
  ON j.ba_unit_id = bu.ba_unit_id
JOIN qld_ladm.qld_la_spatial_unit AS su
  ON su.spatial_unit_id = j.spatial_unit_id
WHERE bu.end_lifespan_version IS NULL
  AND su.end_lifespan_version IS NULL
GROUP BY bu.ba_unit_id, bu.uid, bu.name, bu.ba_unit_type_code
HAVING COUNT(*) > 1
ORDER BY spatial_unit_count DESC, bu.name;


-- 7. Counts and spatial-unit totals by semantic BAUnit type.
WITH per_ba_unit AS (
    SELECT
        bu.ba_unit_id,
        bu.ba_unit_type_code,
        COUNT(DISTINCT su.spatial_unit_id) AS spatial_unit_count,
        SUM(su.area_m2) AS recorded_area_m2
    FROM qld_ladm.qld_la_ba_unit AS bu
    LEFT JOIN qld_ladm.junc_ba_unit_spatial_unit AS j
      ON j.ba_unit_id = bu.ba_unit_id
    LEFT JOIN qld_ladm.qld_la_spatial_unit AS su
      ON su.spatial_unit_id = j.spatial_unit_id
     AND su.end_lifespan_version IS NULL
    WHERE bu.end_lifespan_version IS NULL
    GROUP BY bu.ba_unit_id, bu.ba_unit_type_code
)
SELECT
    ba_unit_type_code,
    COUNT(*) AS ba_unit_count,
    SUM(spatial_unit_count) AS spatial_unit_count,
    ROUND(SUM(recorded_area_m2)::numeric, 3) AS recorded_area_m2
FROM per_ba_unit
GROUP BY ba_unit_type_code
ORDER BY ba_unit_count DESC;

-- 8. Full ownership register, distinguishing provisional IFC ownership.
SELECT
    bu.uid AS ba_unit_uid,
    bu.name AS ba_unit_name,
    bu.ba_unit_type_code,
    r.rid,
    p.pid AS party_pid,
    p.name AS party_name,
    p.party_type_code,
    rr.right_type_code,
    r.share_numerator,
    r.share_denominator,
    r.share_value,
    CASE
        WHEN r.rid LIKE 'IFCOWNERSHIP:%'
          OR p.pid LIKE 'IFCOWNER:%'
        THEN 'Provisional IFC-derived ownership'
        ELSE 'Authoritative or externally entered ownership'
    END AS ownership_source,
    r.time_spec,
    r.begin_lifespan_version
FROM qld_ladm.qld_la_rrr AS r
JOIN qld_ladm.qld_la_rrr_right AS rr
  ON rr.rrr_id = r.rrr_id
JOIN qld_ladm.qld_la_ba_unit AS bu
  ON bu.ba_unit_id = r.ba_unit_id
LEFT JOIN qld_ladm.qld_la_party AS p
  ON p.party_id = r.party_id
WHERE r.end_lifespan_version IS NULL
  AND bu.end_lifespan_version IS NULL
  AND r.rrr_kind = 'right'
  AND rr.right_type_code = 'Ownership'
ORDER BY bu.name, r.rid;


-- 9. Properties associated with a selected owner or party name.
WITH params AS (
    SELECT '%Unspecified owner%'::text AS party_name_pattern
)
SELECT
    p.pid,
    p.name AS party_name,
    bu.uid AS ba_unit_uid,
    bu.name AS ba_unit_name,
    bu.ba_unit_type_code,
    rr.right_type_code,
    r.share_value,
    STRING_AGG(DISTINCT su.label, ', ' ORDER BY su.label) AS spatial_units
FROM qld_ladm.qld_la_party AS p
JOIN qld_ladm.qld_la_rrr AS r
  ON r.party_id = p.party_id
JOIN qld_ladm.qld_la_rrr_right AS rr
  ON rr.rrr_id = r.rrr_id
JOIN qld_ladm.qld_la_ba_unit AS bu
  ON bu.ba_unit_id = r.ba_unit_id
LEFT JOIN qld_ladm.junc_ba_unit_spatial_unit AS j
  ON j.ba_unit_id = bu.ba_unit_id
LEFT JOIN qld_ladm.qld_la_spatial_unit AS su
  ON su.spatial_unit_id = j.spatial_unit_id
CROSS JOIN params
WHERE p.end_lifespan_version IS NULL
  AND r.end_lifespan_version IS NULL
  AND bu.end_lifespan_version IS NULL
  AND p.name ILIKE params.party_name_pattern
GROUP BY
    p.party_id, p.pid, p.name,
    bu.ba_unit_id, bu.uid, bu.name, bu.ba_unit_type_code,
    rr.right_type_code, r.share_value
ORDER BY p.name, bu.name;


-- 10. All RRRs, including right/restriction/responsibility subtype attributes.
SELECT
    bu.uid AS ba_unit_uid,
    bu.name AS ba_unit_name,
    r.rid,
    r.rrr_kind,
    COALESCE(
        rr.right_type_code,
        rs.restriction_type_code,
        rp.responsibility_type_code,
        '[missing subtype]'
    ) AS rrr_type,
    p.pid AS party_pid,
    p.name AS party_name,
    r.share_value,
    rs.party_required,
    rs.area_m2 AS restriction_area_m2,
    r.time_spec,
    r.description,
    COALESCE(rr.notes, rs.notes, rp.notes) AS subtype_notes
FROM qld_ladm.qld_la_rrr AS r
JOIN qld_ladm.qld_la_ba_unit AS bu
  ON bu.ba_unit_id = r.ba_unit_id
LEFT JOIN qld_ladm.qld_la_party AS p
  ON p.party_id = r.party_id
LEFT JOIN qld_ladm.qld_la_rrr_right AS rr
  ON rr.rrr_id = r.rrr_id
LEFT JOIN qld_ladm.qld_la_rrr_restriction AS rs
  ON rs.rrr_id = r.rrr_id
LEFT JOIN qld_ladm.qld_la_rrr_responsibility AS rp
  ON rp.rrr_id = r.rrr_id
WHERE r.end_lifespan_version IS NULL
  AND bu.end_lifespan_version IS NULL
ORDER BY bu.name, r.rrr_kind, r.rid;


-- ============================================================================
-- C. IFC TRACEABILITY AND PROPERTY-SET QUERIES
-- ============================================================================

-- 11. Trace an IFC space GlobalId through SpatialUnit to BAUnit and owner.
WITH params AS (
    SELECT 'REPLACE_WITH_IFC_SPACE_GLOBAL_ID'::text AS ifc_space_global_id
)
SELECT
    im.filename,
    ism.ifc_space_global_id,
    ism.source_space_name,
    ism.source_space_long_name,
    ism.source_storey_name,
    ism.mapping_status,
    ism.mapping_confidence,
    su.suid,
    su.label AS spatial_unit_label,
    bu.uid AS ba_unit_uid,
    bu.name AS ba_unit_name,
    bu.ba_unit_type_code,
    p.pid AS owner_pid,
    p.name AS owner_name,
    r.share_value
FROM qld_ladm.ifc_space_mapping AS ism
JOIN qld_ladm.ifc_model AS im
  ON im.ifc_model_id = ism.ifc_model_id
JOIN qld_ladm.qld_la_spatial_unit AS su
  ON su.spatial_unit_id = ism.spatial_unit_id
LEFT JOIN qld_ladm.junc_ba_unit_spatial_unit AS j
  ON j.spatial_unit_id = su.spatial_unit_id
LEFT JOIN qld_ladm.qld_la_ba_unit AS bu
  ON bu.ba_unit_id = j.ba_unit_id
LEFT JOIN qld_ladm.qld_la_rrr AS r
  ON r.ba_unit_id = bu.ba_unit_id
 AND r.end_lifespan_version IS NULL
LEFT JOIN qld_ladm.qld_la_rrr_right AS rr
  ON rr.rrr_id = r.rrr_id
 AND rr.right_type_code = 'Ownership'
LEFT JOIN qld_ladm.qld_la_party AS p
  ON p.party_id = r.party_id
CROSS JOIN params
WHERE ism.ifc_space_global_id = params.ifc_space_global_id;


-- 12. Trace a BAUnit such as LOT309 back to IFC spaces and source storeys.
WITH params AS (
    SELECT 'LOT309'::text AS ba_unit_name
)
SELECT
    bu.uid AS ba_unit_uid,
    bu.name AS ba_unit_name,
    im.filename,
    ism.ifc_space_global_id,
    ism.source_space_name,
    ism.source_space_long_name,
    ism.source_storey_name,
    ism.mapping_status,
    ism.mapping_confidence,
    su.suid,
    su.label AS spatial_unit_label
FROM qld_ladm.qld_la_ba_unit AS bu
JOIN qld_ladm.junc_ba_unit_spatial_unit AS j
  ON j.ba_unit_id = bu.ba_unit_id
JOIN qld_ladm.qld_la_spatial_unit AS su
  ON su.spatial_unit_id = j.spatial_unit_id
LEFT JOIN qld_ladm.ifc_space_mapping AS ism
  ON ism.spatial_unit_id = su.spatial_unit_id
LEFT JOIN qld_ladm.ifc_model AS im
  ON im.ifc_model_id = ism.ifc_model_id
CROSS JOIN params
WHERE bu.end_lifespan_version IS NULL
  AND UPPER(bu.name) = UPPER(params.ba_unit_name)
ORDER BY ism.source_storey_name, ism.source_space_name;


-- 13. BAUnits spanning more than one IFC building storey.
SELECT
    bu.uid,
    bu.name,
    bu.ba_unit_type_code,
    COUNT(DISTINCT ism.source_storey_name) AS storey_count,
    STRING_AGG(
        DISTINCT ism.source_storey_name,
        ', ' ORDER BY ism.source_storey_name
    ) AS storeys,
    COUNT(DISTINCT ism.ifc_space_global_id) AS ifc_space_count
FROM qld_ladm.qld_la_ba_unit AS bu
JOIN qld_ladm.junc_ba_unit_spatial_unit AS j
  ON j.ba_unit_id = bu.ba_unit_id
JOIN qld_ladm.ifc_space_mapping AS ism
  ON ism.spatial_unit_id = j.spatial_unit_id
WHERE bu.end_lifespan_version IS NULL
GROUP BY bu.ba_unit_id, bu.uid, bu.name, bu.ba_unit_type_code
HAVING COUNT(DISTINCT ism.source_storey_name) > 1
ORDER BY storey_count DESC, bu.name;


-- 14. Distribution of spaces and BAUnits by IFC storey.
SELECT
    COALESCE(ism.source_storey_name, '[unknown storey]') AS storey_name,
    COUNT(DISTINCT ism.ifc_space_global_id) AS ifc_space_count,
    COUNT(DISTINCT ism.spatial_unit_id) AS spatial_unit_count,
    COUNT(DISTINCT j.ba_unit_id) AS ba_unit_count,
    STRING_AGG(DISTINCT bu.name, ', ' ORDER BY bu.name) AS ba_units
FROM qld_ladm.ifc_space_mapping AS ism
LEFT JOIN qld_ladm.junc_ba_unit_spatial_unit AS j
  ON j.spatial_unit_id = ism.spatial_unit_id
LEFT JOIN qld_ladm.qld_la_ba_unit AS bu
  ON bu.ba_unit_id = j.ba_unit_id
GROUP BY COALESCE(ism.source_storey_name, '[unknown storey]')
ORDER BY storey_name;


-- 15. Search all flattened IFC property sets by property name or value.
WITH params AS (
    SELECT '%area%'::text AS search_pattern
)
SELECT
    im.filename,
    isp.ifc_space_global_id,
    ism.source_space_name,
    ism.source_storey_name,
    isp.property_set_name,
    isp.property_name,
    isp.property_value,
    su.suid,
    su.label AS spatial_unit_label,
    bu.name AS ba_unit_name
FROM qld_ladm.ifc_space_property AS isp
JOIN qld_ladm.ifc_model AS im
  ON im.ifc_model_id = isp.ifc_model_id
LEFT JOIN qld_ladm.ifc_space_mapping AS ism
  ON ism.ifc_model_id = isp.ifc_model_id
 AND ism.ifc_space_global_id = isp.ifc_space_global_id
LEFT JOIN qld_ladm.qld_la_spatial_unit AS su
  ON su.spatial_unit_id = ism.spatial_unit_id
LEFT JOIN qld_ladm.junc_ba_unit_spatial_unit AS j
  ON j.spatial_unit_id = su.spatial_unit_id
LEFT JOIN qld_ladm.qld_la_ba_unit AS bu
  ON bu.ba_unit_id = j.ba_unit_id
CROSS JOIN params
WHERE isp.property_name ILIKE params.search_pattern
   OR isp.property_value ILIKE params.search_pattern
ORDER BY
    im.filename,
    ism.source_storey_name,
    ism.source_space_name,
    isp.property_set_name,
    isp.property_name;


-- 16. Mapping-quality summary and mappings needing human review.
SELECT
    im.filename,
    ism.mapping_status,
    COUNT(*) AS mapping_count,
    ROUND(AVG(ism.mapping_confidence)::numeric, 3) AS average_confidence,
    MIN(ism.mapping_confidence) AS minimum_confidence,
    MAX(ism.mapping_confidence) AS maximum_confidence
FROM qld_ladm.ifc_space_mapping AS ism
JOIN qld_ladm.ifc_model AS im
  ON im.ifc_model_id = ism.ifc_model_id
GROUP BY im.filename, ism.mapping_status
ORDER BY im.filename, ism.mapping_status;


-- ============================================================================
-- D. DATA-QUALITY AND LADM INTEGRITY QUERIES
-- ============================================================================

-- 17. BAUnits with no linked spatial units. Expected result: zero rows.
SELECT
    bu.uid,
    bu.name,
    bu.ba_unit_type_code
FROM qld_ladm.qld_la_ba_unit AS bu
LEFT JOIN qld_ladm.junc_ba_unit_spatial_unit AS j
  ON j.ba_unit_id = bu.ba_unit_id
WHERE bu.end_lifespan_version IS NULL
GROUP BY bu.ba_unit_id, bu.uid, bu.name, bu.ba_unit_type_code
HAVING COUNT(j.spatial_unit_id) = 0
ORDER BY bu.name;


-- 18. Active BAUnits with no active Ownership RRR. Expected result: zero rows.
SELECT
    bu.uid,
    bu.name,
    bu.ba_unit_type_code
FROM qld_ladm.qld_la_ba_unit AS bu
WHERE bu.end_lifespan_version IS NULL
  AND NOT EXISTS (
      SELECT 1
      FROM qld_ladm.qld_la_rrr AS r
      JOIN qld_ladm.qld_la_rrr_right AS rr
        ON rr.rrr_id = r.rrr_id
      WHERE r.ba_unit_id = bu.ba_unit_id
        AND r.end_lifespan_version IS NULL
        AND r.rrr_kind = 'right'
        AND rr.right_type_code = 'Ownership'
  )
ORDER BY bu.name;


-- 19. Spatial units linked to zero or multiple active BAUnits.
SELECT
    su.suid,
    su.label,
    COUNT(DISTINCT bu.ba_unit_id) AS active_ba_unit_count,
    STRING_AGG(DISTINCT bu.name, ', ' ORDER BY bu.name) AS ba_units,
    CASE
        WHEN COUNT(DISTINCT bu.ba_unit_id) = 0 THEN 'UNLINKED'
        WHEN COUNT(DISTINCT bu.ba_unit_id) = 1 THEN 'OK'
        ELSE 'MULTIPLE BAUNITS - REVIEW'
    END AS status
FROM qld_ladm.qld_la_spatial_unit AS su
LEFT JOIN qld_ladm.junc_ba_unit_spatial_unit AS j
  ON j.spatial_unit_id = su.spatial_unit_id
LEFT JOIN qld_ladm.qld_la_ba_unit AS bu
  ON bu.ba_unit_id = j.ba_unit_id
 AND bu.end_lifespan_version IS NULL
WHERE su.end_lifespan_version IS NULL
GROUP BY su.spatial_unit_id, su.suid, su.label
HAVING COUNT(DISTINCT bu.ba_unit_id) <> 1
ORDER BY active_ba_unit_count DESC, su.label;


-- 20. RRR subtype and ownership-share integrity checks.
SELECT
    'RRR subtype mismatch' AS issue_type,
    v.rid AS identifier,
    v.rrr_kind AS detail_1,
    v.integrity_status AS detail_2
FROM qld_ladm.vw_qld_la_rrr_subtype_integrity AS v
WHERE v.integrity_status <> 'OK'

UNION ALL

SELECT
    'RRR share sum is not 1' AS issue_type,
    bu.uid AS identifier,
    s.rrr_kind AS detail_1,
    CONCAT(s.rrr_type_code, ': total=', s.total_share) AS detail_2
FROM qld_ladm.vw_qld_la_rrr_share_sum_issues AS s
JOIN qld_ladm.qld_la_ba_unit AS bu
  ON bu.ba_unit_id = s.ba_unit_id

UNION ALL

SELECT
    'Restriction requires party' AS issue_type,
    v.rid AS identifier,
    'restriction' AS detail_1,
    'party_id is NULL' AS detail_2
FROM qld_ladm.vw_qld_la_restriction_party_requirement_issues AS v
ORDER BY issue_type, identifier;


-- 21. Duplicate active stable identifiers. Expected result: zero rows.
WITH duplicate_ids AS (
    SELECT 'BAUnit uid' AS entity, uid AS stable_id, COUNT(*) AS duplicate_count
    FROM qld_ladm.qld_la_ba_unit
    WHERE end_lifespan_version IS NULL
    GROUP BY uid
    HAVING COUNT(*) > 1

    UNION ALL

    SELECT 'SpatialUnit suid', suid, COUNT(*)
    FROM qld_ladm.qld_la_spatial_unit
    WHERE end_lifespan_version IS NULL
    GROUP BY suid
    HAVING COUNT(*) > 1

    UNION ALL

    SELECT 'Party pid', pid, COUNT(*)
    FROM qld_ladm.qld_la_party
    WHERE end_lifespan_version IS NULL
    GROUP BY pid
    HAVING COUNT(*) > 1

    UNION ALL

    SELECT 'RRR rid', rid, COUNT(*)
    FROM qld_ladm.qld_la_rrr
    WHERE end_lifespan_version IS NULL
    GROUP BY rid
    HAVING COUNT(*) > 1
)
SELECT *
FROM duplicate_ids
ORDER BY entity, stable_id;


-- ============================================================================
-- E. SPATIAL AND 3D POSTGIS QUERIES
-- ============================================================================

-- 22. Geometry QA: type, SRID, Z dimension, closure, and bounding ranges.
SELECT
    su.suid,
    su.label,
    ST_GeometryType(su.geom) AS geometry_type,
    ST_SRID(su.geom) AS srid,
    ST_CoordDim(su.geom) AS coordinate_dimension,
    ST_IsValid(su.geom) AS is_valid,
    ST_IsClosed(su.geom) AS is_closed_surface,
    ROUND(ST_XMin(Box3D(su.geom))::numeric, 3) AS xmin,
    ROUND(ST_XMax(Box3D(su.geom))::numeric, 3) AS xmax,
    ROUND(ST_YMin(Box3D(su.geom))::numeric, 3) AS ymin,
    ROUND(ST_YMax(Box3D(su.geom))::numeric, 3) AS ymax,
    ROUND(ST_ZMin(Box3D(su.geom))::numeric, 3) AS zmin,
    ROUND(ST_ZMax(Box3D(su.geom))::numeric, 3) AS zmax,
    ROUND((ST_ZMax(Box3D(su.geom)) - ST_ZMin(Box3D(su.geom)))::numeric, 3)
        AS height_m
FROM qld_ladm.qld_la_spatial_unit AS su
WHERE su.end_lifespan_version IS NULL
  AND su.geom IS NOT NULL
ORDER BY su.label;


-- 23. Overall 3D dataset extent.
SELECT
    ST_3DExtent(geom) AS dataset_box3d,
    ROUND(ST_XMin(ST_3DExtent(geom))::numeric, 3) AS xmin,
    ROUND(ST_XMax(ST_3DExtent(geom))::numeric, 3) AS xmax,
    ROUND(ST_YMin(ST_3DExtent(geom))::numeric, 3) AS ymin,
    ROUND(ST_YMax(ST_3DExtent(geom))::numeric, 3) AS ymax,
    ROUND(ST_ZMin(ST_3DExtent(geom))::numeric, 3) AS zmin,
    ROUND(ST_ZMax(ST_3DExtent(geom))::numeric, 3) AS zmax
FROM qld_ladm.qld_la_spatial_unit
WHERE end_lifespan_version IS NULL
  AND geom IS NOT NULL;


-- 24. True 3D volume of each closed PolyhedralSurface (PostGIS 3.5+).
-- CG_Volume(surface) returns zero, so the closed surface is cast to a solid.
SELECT
    su.suid,
    su.label,
    bu.name AS ba_unit_name,
    ST_GeometryType(su.geom) AS geometry_type,
    ST_IsClosed(su.geom) AS is_closed,
    CASE
        WHEN su.geom IS NULL THEN NULL
        WHEN ST_IsClosed(su.geom)
        THEN ROUND(CG_Volume(CG_MakeSolid(su.geom))::numeric, 3)
        ELSE NULL
    END AS computed_volume_m3,
    su.volume_m3 AS recorded_volume_m3
FROM qld_ladm.qld_la_spatial_unit AS su
LEFT JOIN qld_ladm.junc_ba_unit_spatial_unit AS j
  ON j.spatial_unit_id = su.spatial_unit_id
LEFT JOIN qld_ladm.qld_la_ba_unit AS bu
  ON bu.ba_unit_id = j.ba_unit_id
WHERE su.end_lifespan_version IS NULL
ORDER BY bu.name, su.label;


-- 25. Aggregate 3D volume and elevation range for every BAUnit.
SELECT
    bu.uid,
    bu.name,
    bu.ba_unit_type_code,
    COUNT(su.spatial_unit_id) AS spatial_unit_count,
    ROUND(SUM(
        CASE
            WHEN su.geom IS NOT NULL AND ST_IsClosed(su.geom)
            THEN CG_Volume(CG_MakeSolid(su.geom))
            ELSE 0
        END
    )::numeric, 3) AS computed_volume_m3,
    ROUND(MIN(ST_ZMin(Box3D(su.geom)))::numeric, 3) AS minimum_z,
    ROUND(MAX(ST_ZMax(Box3D(su.geom)))::numeric, 3) AS maximum_z,
    ROUND((
        MAX(ST_ZMax(Box3D(su.geom))) -
        MIN(ST_ZMin(Box3D(su.geom)))
    )::numeric, 3) AS overall_height_m
FROM qld_ladm.qld_la_ba_unit AS bu
JOIN qld_ladm.junc_ba_unit_spatial_unit AS j
  ON j.ba_unit_id = bu.ba_unit_id
JOIN qld_ladm.qld_la_spatial_unit AS su
  ON su.spatial_unit_id = j.spatial_unit_id
WHERE bu.end_lifespan_version IS NULL
  AND su.end_lifespan_version IS NULL
  AND su.geom IS NOT NULL
GROUP BY bu.ba_unit_id, bu.uid, bu.name, bu.ba_unit_type_code
ORDER BY computed_volume_m3 DESC;


-- 26. Potential positive-volume overlaps between spaces in different BAUnits.
-- This is computationally expensive. It first filters by XY and Z bounding boxes.
WITH candidates AS (
    SELECT
        a.spatial_unit_id AS a_id,
        a.suid AS a_suid,
        a.label AS a_label,
        ba.name AS a_ba_unit,
        a.geom AS a_geom,
        b.spatial_unit_id AS b_id,
        b.suid AS b_suid,
        b.label AS b_label,
        bb.name AS b_ba_unit,
        b.geom AS b_geom
    FROM qld_ladm.qld_la_spatial_unit AS a
    JOIN qld_ladm.junc_ba_unit_spatial_unit AS ja
      ON ja.spatial_unit_id = a.spatial_unit_id
    JOIN qld_ladm.qld_la_ba_unit AS ba
      ON ba.ba_unit_id = ja.ba_unit_id
    JOIN qld_ladm.qld_la_spatial_unit AS b
      ON a.spatial_unit_id < b.spatial_unit_id
     AND a.geom && b.geom
     AND ST_ZMin(Box3D(a.geom)) < ST_ZMax(Box3D(b.geom))
     AND ST_ZMax(Box3D(a.geom)) > ST_ZMin(Box3D(b.geom))
    JOIN qld_ladm.junc_ba_unit_spatial_unit AS jb
      ON jb.spatial_unit_id = b.spatial_unit_id
    JOIN qld_ladm.qld_la_ba_unit AS bb
      ON bb.ba_unit_id = jb.ba_unit_id
    WHERE a.end_lifespan_version IS NULL
      AND b.end_lifespan_version IS NULL
      AND ba.end_lifespan_version IS NULL
      AND bb.end_lifespan_version IS NULL
      AND ba.ba_unit_id <> bb.ba_unit_id
      AND ST_IsClosed(a.geom)
      AND ST_IsClosed(b.geom)
), intersections AS (
    SELECT
        *,
        CG_3DIntersection(
            CG_MakeSolid(a_geom),
            CG_MakeSolid(b_geom)
        ) AS intersection_geom
    FROM candidates
)
SELECT
    a_suid,
    a_label,
    a_ba_unit,
    b_suid,
    b_label,
    b_ba_unit,
    ROUND(CG_Volume(intersection_geom)::numeric, 6) AS overlap_volume_m3
FROM intersections
WHERE NOT ST_IsEmpty(intersection_geom)
  AND ST_Dimension(intersection_geom) = 3
  AND CG_Volume(intersection_geom) > 0.000001
ORDER BY overlap_volume_m3 DESC;


-- 27. Spaces that touch or are within 1 cm in 3D, excluding same BAUnit pairs.
-- Adjust tolerance_m to suit geometry precision.
WITH params AS (
    SELECT 0.01::double precision AS tolerance_m
)
SELECT
    a.suid AS spatial_unit_a,
    a.label AS label_a,
    ba.name AS ba_unit_a,
    b.suid AS spatial_unit_b,
    b.label AS label_b,
    bb.name AS ba_unit_b,
    ROUND(ST_3DDistance(a.geom, b.geom)::numeric, 6) AS distance_m
FROM qld_ladm.qld_la_spatial_unit AS a
JOIN qld_ladm.junc_ba_unit_spatial_unit AS ja
  ON ja.spatial_unit_id = a.spatial_unit_id
JOIN qld_ladm.qld_la_ba_unit AS ba
  ON ba.ba_unit_id = ja.ba_unit_id
JOIN qld_ladm.qld_la_spatial_unit AS b
  ON a.spatial_unit_id < b.spatial_unit_id
JOIN qld_ladm.junc_ba_unit_spatial_unit AS jb
  ON jb.spatial_unit_id = b.spatial_unit_id
JOIN qld_ladm.qld_la_ba_unit AS bb
  ON bb.ba_unit_id = jb.ba_unit_id
CROSS JOIN params
WHERE a.geom IS NOT NULL
  AND b.geom IS NOT NULL
  AND ba.ba_unit_id <> bb.ba_unit_id
  AND ST_3DDWithin(a.geom, b.geom, params.tolerance_m)
ORDER BY distance_m, ba.name, bb.name;


-- 28. Nearest spatial units to a selected BAUnit in true 3D distance.
WITH params AS (
    SELECT 'LOT309'::text AS ba_unit_name, 10::integer AS result_limit
), selected_spaces AS (
    SELECT su.spatial_unit_id, su.geom
    FROM qld_ladm.qld_la_ba_unit AS bu
    JOIN qld_ladm.junc_ba_unit_spatial_unit AS j
      ON j.ba_unit_id = bu.ba_unit_id
    JOIN qld_ladm.qld_la_spatial_unit AS su
      ON su.spatial_unit_id = j.spatial_unit_id
    CROSS JOIN params
    WHERE UPPER(bu.name) = UPPER(params.ba_unit_name)
      AND bu.end_lifespan_version IS NULL
      AND su.end_lifespan_version IS NULL
      AND su.geom IS NOT NULL
), distances AS (
    SELECT
        bu.uid,
        bu.name AS nearby_ba_unit,
        bu.ba_unit_type_code,
        MIN(ST_3DDistance(source.geom, target.geom)) AS minimum_3d_distance_m
    FROM selected_spaces AS source
    JOIN qld_ladm.qld_la_spatial_unit AS target
      ON target.spatial_unit_id <> source.spatial_unit_id
     AND target.end_lifespan_version IS NULL
     AND target.geom IS NOT NULL
    JOIN qld_ladm.junc_ba_unit_spatial_unit AS j
      ON j.spatial_unit_id = target.spatial_unit_id
    JOIN qld_ladm.qld_la_ba_unit AS bu
      ON bu.ba_unit_id = j.ba_unit_id
    CROSS JOIN params
    WHERE UPPER(bu.name) <> UPPER(params.ba_unit_name)
      AND bu.end_lifespan_version IS NULL
    GROUP BY bu.ba_unit_id, bu.uid, bu.name, bu.ba_unit_type_code
)
SELECT
    uid,
    nearby_ba_unit,
    ba_unit_type_code,
    ROUND(minimum_3d_distance_m::numeric, 3) AS minimum_3d_distance_m
FROM distances
ORDER BY minimum_3d_distance_m
LIMIT (SELECT result_limit FROM params);


-- 29. Vertically stacked BAUnits: overlapping XY envelopes but separated in Z.
WITH ba_extents AS (
    SELECT
        bu.ba_unit_id,
        bu.uid,
        bu.name,
        bu.ba_unit_type_code,
        ST_Envelope(ST_Collect(ST_Force2D(su.geom))) AS xy_envelope,
        MIN(ST_ZMin(Box3D(su.geom))) AS zmin,
        MAX(ST_ZMax(Box3D(su.geom))) AS zmax
    FROM qld_ladm.qld_la_ba_unit AS bu
    JOIN qld_ladm.junc_ba_unit_spatial_unit AS j
      ON j.ba_unit_id = bu.ba_unit_id
    JOIN qld_ladm.qld_la_spatial_unit AS su
      ON su.spatial_unit_id = j.spatial_unit_id
    WHERE bu.end_lifespan_version IS NULL
      AND su.end_lifespan_version IS NULL
      AND su.geom IS NOT NULL
    GROUP BY bu.ba_unit_id, bu.uid, bu.name, bu.ba_unit_type_code
)
SELECT
    lower_ba.uid AS lower_uid,
    lower_ba.name AS lower_ba_unit,
    ROUND(lower_ba.zmin::numeric, 3) AS lower_zmin,
    ROUND(lower_ba.zmax::numeric, 3) AS lower_zmax,
    upper_ba.uid AS upper_uid,
    upper_ba.name AS upper_ba_unit,
    ROUND(upper_ba.zmin::numeric, 3) AS upper_zmin,
    ROUND(upper_ba.zmax::numeric, 3) AS upper_zmax,
    ROUND((upper_ba.zmin - lower_ba.zmax)::numeric, 3) AS vertical_gap_m
FROM ba_extents AS lower_ba
JOIN ba_extents AS upper_ba
  ON lower_ba.ba_unit_id <> upper_ba.ba_unit_id
 AND lower_ba.zmax <= upper_ba.zmin
 AND ST_Intersects(lower_ba.xy_envelope, upper_ba.xy_envelope)
WHERE lower_ba.ba_unit_id < upper_ba.ba_unit_id
ORDER BY vertical_gap_m, lower_ba.name, upper_ba.name;


-- 30. Lots within a selected 3D distance of common-property BAUnits.
WITH params AS (
    SELECT 1.0::double precision AS maximum_distance_m
)
SELECT
    lot.uid AS lot_uid,
    lot.name AS lot_name,
    cp.uid AS common_property_uid,
    cp.name AS common_property_name,
    ROUND(MIN(ST_3DDistance(lot_su.geom, cp_su.geom))::numeric, 3)
        AS minimum_3d_distance_m
FROM qld_ladm.qld_la_ba_unit AS lot
JOIN qld_ladm.junc_ba_unit_spatial_unit AS lot_j
  ON lot_j.ba_unit_id = lot.ba_unit_id
JOIN qld_ladm.qld_la_spatial_unit AS lot_su
  ON lot_su.spatial_unit_id = lot_j.spatial_unit_id
JOIN qld_ladm.qld_la_ba_unit AS cp
  ON cp.ba_unit_type_code = 'CommonProperty'
JOIN qld_ladm.junc_ba_unit_spatial_unit AS cp_j
  ON cp_j.ba_unit_id = cp.ba_unit_id
JOIN qld_ladm.qld_la_spatial_unit AS cp_su
  ON cp_su.spatial_unit_id = cp_j.spatial_unit_id
CROSS JOIN params
WHERE lot.ba_unit_type_code = 'Lot'
  AND lot.end_lifespan_version IS NULL
  AND cp.end_lifespan_version IS NULL
  AND lot_su.end_lifespan_version IS NULL
  AND cp_su.end_lifespan_version IS NULL
  AND lot_su.geom IS NOT NULL
  AND cp_su.geom IS NOT NULL
  AND ST_3DDWithin(lot_su.geom, cp_su.geom, params.maximum_distance_m)
GROUP BY lot.ba_unit_id, lot.uid, lot.name, cp.ba_unit_id, cp.uid, cp.name
ORDER BY lot.name, minimum_3d_distance_m, cp.name;


-- 31. Spatial units close to a user-supplied 3D coordinate in EPSG:7856.
WITH params AS (
    SELECT
        502940.8638020914::double precision AS x,
        6961477.519634226::double precision AS y,
        0.0::double precision AS z,
        20.0::double precision AS radius_m,
        7856::integer AS srid
), query_point AS (
    SELECT
        ST_SetSRID(ST_MakePoint(x, y, z), srid) AS geom,
        radius_m
    FROM params
)
SELECT
    su.suid,
    su.label,
    bu.name AS ba_unit_name,
    bu.ba_unit_type_code,
    ROUND(ST_3DDistance(su.geom, qp.geom)::numeric, 3) AS distance_m
FROM qld_ladm.qld_la_spatial_unit AS su
LEFT JOIN qld_ladm.junc_ba_unit_spatial_unit AS j
  ON j.spatial_unit_id = su.spatial_unit_id
LEFT JOIN qld_ladm.qld_la_ba_unit AS bu
  ON bu.ba_unit_id = j.ba_unit_id
CROSS JOIN query_point AS qp
WHERE su.end_lifespan_version IS NULL
  AND su.geom IS NOT NULL
  AND ST_3DDWithin(su.geom, qp.geom, qp.radius_m)
ORDER BY distance_m, su.label;


-- 32. Generate GeoJSON features for the spaces belonging to one BAUnit.
-- PolyhedralSurface faces are dumped to ordinary Polygon Z geometries because
-- GeoJSON supports SFS geometry types, not PolyhedralSurface or TIN directly.
WITH params AS (
    SELECT 'LOT309'::text AS ba_unit_name
), space_faces AS (
    SELECT
        su.spatial_unit_id,
        su.suid,
        su.label,
        bu.uid AS ba_unit_uid,
        bu.name AS ba_unit_name,
        bu.ba_unit_type_code,
        ST_Collect(face.geom) AS face_collection
    FROM qld_ladm.qld_la_ba_unit AS bu
    JOIN qld_ladm.junc_ba_unit_spatial_unit AS j
      ON j.ba_unit_id = bu.ba_unit_id
    JOIN qld_ladm.qld_la_spatial_unit AS su
      ON su.spatial_unit_id = j.spatial_unit_id
    CROSS JOIN params
    CROSS JOIN LATERAL ST_Dump(su.geom) AS face
    WHERE UPPER(bu.name) = UPPER(params.ba_unit_name)
      AND bu.end_lifespan_version IS NULL
      AND su.end_lifespan_version IS NULL
      AND su.geom IS NOT NULL
    GROUP BY
        su.spatial_unit_id, su.suid, su.label,
        bu.uid, bu.name, bu.ba_unit_type_code
), features AS (
    SELECT
        jsonb_build_object(
            'type', 'Feature',
            'id', suid,
            'geometry', ST_AsGeoJSON(
                ST_Transform(face_collection, 4326), 9, 0
            )::jsonb,
            'properties', jsonb_build_object(
                'suid', suid,
                'space_label', label,
                'ba_unit_uid', ba_unit_uid,
                'ba_unit_name', ba_unit_name,
                'ba_unit_type', ba_unit_type_code
            )
        ) AS feature
    FROM space_faces
)
SELECT jsonb_build_object(
    'type', 'FeatureCollection',
    'features', COALESCE(jsonb_agg(feature), '[]'::jsonb)
) AS geojson
FROM features;

-- ============================================================================
-- F. TEMPORAL AND ADMINISTRATIVE QUERIES
-- ============================================================================

-- 33. RRRs that are legally effective at a selected timestamp.
WITH params AS (
    SELECT TIMESTAMPTZ '2026-07-13 10:00:00+10' AS at_time
)
SELECT
    bu.uid AS ba_unit_uid,
    bu.name AS ba_unit_name,
    r.rid,
    r.rrr_kind,
    COALESCE(
        rr.right_type_code,
        rs.restriction_type_code,
        rp.responsibility_type_code
    ) AS rrr_type,
    p.name AS party_name,
    r.share_value,
    r.time_spec
FROM qld_ladm.qld_la_rrr AS r
JOIN qld_ladm.qld_la_ba_unit AS bu
  ON bu.ba_unit_id = r.ba_unit_id
LEFT JOIN qld_ladm.qld_la_party AS p
  ON p.party_id = r.party_id
LEFT JOIN qld_ladm.qld_la_rrr_right AS rr
  ON rr.rrr_id = r.rrr_id
LEFT JOIN qld_ladm.qld_la_rrr_restriction AS rs
  ON rs.rrr_id = r.rrr_id
LEFT JOIN qld_ladm.qld_la_rrr_responsibility AS rp
  ON rp.rrr_id = r.rrr_id
CROSS JOIN params
WHERE r.end_lifespan_version IS NULL
  AND bu.end_lifespan_version IS NULL
  AND (
      r.time_spec IS NULL
      OR r.time_spec @> params.at_time
  )
ORDER BY bu.name, r.rrr_kind, r.rid;


-- 34. Spatial units with addresses and administrative-area membership.
SELECT
    su.suid,
    su.label,
    bu.name AS ba_unit_name,
    a.adrid,
    a.full_address,
    jsa.address_role,
    admin_su.suid AS admin_area_suid,
    admin_su.label AS admin_area_label,
    aa.aid AS admin_area_identifier,
    aa.administrative_type_code
FROM qld_ladm.qld_la_spatial_unit AS su
LEFT JOIN qld_ladm.junc_ba_unit_spatial_unit AS jbu
  ON jbu.spatial_unit_id = su.spatial_unit_id
LEFT JOIN qld_ladm.qld_la_ba_unit AS bu
  ON bu.ba_unit_id = jbu.ba_unit_id
LEFT JOIN qld_ladm.junc_spatial_unit_address AS jsa
  ON jsa.spatial_unit_id = su.spatial_unit_id
LEFT JOIN qld_ladm.qld_la_address AS a
  ON a.address_id = jsa.address_id
LEFT JOIN qld_ladm.junc_spatial_unit_admin_area AS jsaa
  ON jsaa.spatial_unit_id = su.spatial_unit_id
LEFT JOIN qld_ladm.qld_la_admin_area AS aa
  ON aa.spatial_unit_id = jsaa.admin_area_spatial_unit_id
LEFT JOIN qld_ladm.qld_la_spatial_unit AS admin_su
  ON admin_su.spatial_unit_id = aa.spatial_unit_id
WHERE su.end_lifespan_version IS NULL
ORDER BY su.label, a.full_address, admin_su.label;


-- 35. Explicit and computed relationships between spatial units.
SELECT
    rel.relation_kind,
    source.suid AS source_suid,
    source.label AS source_label,
    target.suid AS target_suid,
    target.label AS target_label,
    rel.description,
    ST_GeometryType(rel.relationship_geom) AS relationship_geometry_type,
    rel.begin_lifespan_version,
    rel.end_lifespan_version
FROM qld_ladm.junc_spatial_unit_relation AS rel
JOIN qld_ladm.qld_la_spatial_unit AS source
  ON source.spatial_unit_id = rel.from_spatial_unit_id
JOIN qld_ladm.qld_la_spatial_unit AS target
  ON target.spatial_unit_id = rel.to_spatial_unit_id
WHERE rel.end_lifespan_version IS NULL
ORDER BY rel.relation_kind, source.label, target.label;
