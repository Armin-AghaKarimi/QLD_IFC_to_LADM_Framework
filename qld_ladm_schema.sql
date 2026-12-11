--
-- PostgreSQL database dump
--

\restrict fCyaxch3eNR1QU0adqrGXUoA3kvA4evxp5VKczgUi23VJkgQAIujA0odMbkc8b6

-- Dumped from database version 16.14
-- Dumped by pg_dump version 16.14

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: qld_ladm; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA qld_ladm;


--
-- Name: enforce_restriction_party_required(); Type: FUNCTION; Schema: qld_ladm; Owner: -
--

CREATE FUNCTION qld_ladm.enforce_restriction_party_required() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    parent_party_id uuid;
BEGIN
    SELECT r.party_id
      INTO parent_party_id
      FROM qld_ladm.qld_la_rrr AS r
     WHERE r.rrr_id = NEW.rrr_id;

    IF NEW.party_required IS true
       AND parent_party_id IS NULL THEN
        RAISE EXCEPTION
            'Restriction % requires a party because party_required is true.',
            NEW.rrr_id;
    END IF;

    RETURN NEW;
END;
$$;


--
-- Name: enforce_rrr_party_requirement_on_update(); Type: FUNCTION; Schema: qld_ladm; Owner: -
--

CREATE FUNCTION qld_ladm.enforce_rrr_party_requirement_on_update() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    restriction_requires_party boolean;
BEGIN
    IF NEW.rrr_kind IN ('right', 'responsibility')
       AND NEW.party_id IS NULL THEN
        RAISE EXCEPTION
            'RRR % requires a party because rrr_kind is %.',
            NEW.rrr_id,
            NEW.rrr_kind;
    END IF;

    IF NEW.rrr_kind = 'restriction'
       AND NEW.party_id IS NULL THEN

        SELECT COALESCE(rr.party_required, false)
          INTO restriction_requires_party
          FROM qld_ladm.qld_la_rrr_restriction AS rr
         WHERE rr.rrr_id = NEW.rrr_id;

        IF COALESCE(restriction_requires_party, false) IS true THEN
            RAISE EXCEPTION
                'Restriction % requires a party because party_required is true.',
                NEW.rrr_id;
        END IF;
    END IF;

    RETURN NEW;
END;
$$;


--
-- Name: enforce_rrr_subtype_kind(); Type: FUNCTION; Schema: qld_ladm; Owner: -
--

CREATE FUNCTION qld_ladm.enforce_rrr_subtype_kind() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    parent_kind   text;
    required_kind text;
BEGIN
    SELECT r.rrr_kind
      INTO parent_kind
      FROM qld_ladm.qld_la_rrr AS r
     WHERE r.rrr_id = NEW.rrr_id;

    IF parent_kind IS NULL THEN
        RAISE EXCEPTION
            'Parent qld_la_rrr row % does not exist.',
            NEW.rrr_id;
    END IF;

    required_kind :=
        CASE TG_TABLE_NAME
            WHEN 'qld_la_rrr_right' THEN 'right'
            WHEN 'qld_la_rrr_restriction' THEN 'restriction'
            WHEN 'qld_la_rrr_responsibility' THEN 'responsibility'
            ELSE NULL
        END;

    IF required_kind IS NULL THEN
        RAISE EXCEPTION
            'Unsupported RRR subtype table: %',
            TG_TABLE_NAME;
    END IF;

    IF parent_kind <> required_kind THEN
        RAISE EXCEPTION
            'RRR subtype mismatch: table % requires rrr_kind = %, but parent row has rrr_kind = %.',
            TG_TABLE_NAME,
            required_kind,
            parent_kind;
    END IF;

    RETURN NEW;
END;
$$;


--
-- Name: prevent_rrr_kind_change(); Type: FUNCTION; Schema: qld_ladm; Owner: -
--

CREATE FUNCTION qld_ladm.prevent_rrr_kind_change() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF OLD.rrr_kind <> NEW.rrr_kind THEN
        RAISE EXCEPTION
            'rrr_kind cannot be changed after creation. Delete and recreate the RRR subtype row instead.';
    END IF;

    RETURN NEW;
END;
$$;


--
-- Name: set_updated_at(); Type: FUNCTION; Schema: qld_ladm; Owner: -
--

CREATE FUNCTION qld_ladm.set_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    NEW.updated_at := now();
    RETURN NEW;
END;
$$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: ifc_model; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.ifc_model (
    ifc_model_id uuid DEFAULT gen_random_uuid() NOT NULL,
    filename text NOT NULL,
    file_sha256 text,
    ifc_schema text,
    project_global_id text,
    source_path text,
    imported_at timestamp with time zone DEFAULT now() NOT NULL,
    description text
);


--
-- Name: TABLE ifc_model; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON TABLE qld_ladm.ifc_model IS 'Project extension capturing IFC-model provenance. This is not a core LADM class.';


--
-- Name: ifc_space_mapping; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.ifc_space_mapping (
    ifc_space_mapping_id uuid DEFAULT gen_random_uuid() NOT NULL,
    ifc_model_id uuid NOT NULL,
    ifc_space_global_id text NOT NULL,
    spatial_unit_id uuid NOT NULL,
    mapping_status text DEFAULT 'candidate'::text NOT NULL,
    mapping_confidence numeric,
    mapping_method text,
    source_space_name text,
    source_space_long_name text,
    source_storey_name text,
    notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_ifc_space_mapping_confidence CHECK (((mapping_confidence IS NULL) OR ((mapping_confidence >= (0)::numeric) AND (mapping_confidence <= (1)::numeric)))),
    CONSTRAINT chk_ifc_space_mapping_status CHECK ((mapping_status = ANY (ARRAY['candidate'::text, 'validated'::text, 'rejected'::text])))
);


--
-- Name: TABLE ifc_space_mapping; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON TABLE qld_ladm.ifc_space_mapping IS 'Project extension linking IFC IfcSpace.GlobalId values to candidate or validated LADM spatial units.';


--
-- Name: ifc_space_property; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.ifc_space_property (
    ifc_space_property_id uuid DEFAULT gen_random_uuid() NOT NULL,
    ifc_model_id uuid NOT NULL,
    ifc_space_global_id text NOT NULL,
    property_set_name text NOT NULL,
    property_name text NOT NULL,
    property_value text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: junc_ba_unit_spatial_unit; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.junc_ba_unit_spatial_unit (
    ba_unit_id uuid NOT NULL,
    spatial_unit_id uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE junc_ba_unit_spatial_unit; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON TABLE qld_ladm.junc_ba_unit_spatial_unit IS 'Many-to-many relationship between BA units and spatial units.';


--
-- Name: junc_party_ba_unit; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.junc_party_ba_unit (
    party_id uuid NOT NULL,
    ba_unit_id uuid NOT NULL,
    relationship_note text,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE junc_party_ba_unit; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON TABLE qld_ladm.junc_party_ba_unit IS 'Implements the optional baunitAsParty association. It is not a replacement for qld_la_rrr.party_id.';


--
-- Name: junc_party_party_role; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.junc_party_party_role (
    party_id uuid NOT NULL,
    party_role_type_code text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE junc_party_party_role; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON TABLE qld_ladm.junc_party_party_role IS 'Normalised implementation of the multi-valued LA_Party.role attribute.';


--
-- Name: junc_spatial_unit_address; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.junc_spatial_unit_address (
    spatial_unit_id uuid NOT NULL,
    address_id uuid NOT NULL,
    address_role text,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE junc_spatial_unit_address; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON TABLE qld_ladm.junc_spatial_unit_address IS 'Normalised implementation of LA_SpatialUnit.extAddressID. Allows multiple addresses per spatial unit and qld_la_address reuse.';


--
-- Name: junc_spatial_unit_admin_area; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.junc_spatial_unit_admin_area (
    spatial_unit_id uuid NOT NULL,
    admin_area_spatial_unit_id uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE junc_spatial_unit_admin_area; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON TABLE qld_ladm.junc_spatial_unit_admin_area IS 'Recommended implementation link between spatial units and QLD_AdminArea subtype records.';


--
-- Name: junc_spatial_unit_relation; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.junc_spatial_unit_relation (
    spatial_unit_relation_id uuid DEFAULT gen_random_uuid() NOT NULL,
    from_spatial_unit_id uuid NOT NULL,
    to_spatial_unit_id uuid NOT NULL,
    relation_kind text NOT NULL,
    relationship_geom public.geometry,
    description text,
    begin_lifespan_version timestamp with time zone DEFAULT now() NOT NULL,
    end_lifespan_version timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_junc_spatial_unit_relation_lifespan CHECK (((end_lifespan_version IS NULL) OR (end_lifespan_version >= begin_lifespan_version))),
    CONSTRAINT chk_junc_spatial_unit_relation_not_self CHECK ((from_spatial_unit_id <> to_spatial_unit_id))
);


--
-- Name: TABLE junc_spatial_unit_relation; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON TABLE qld_ladm.junc_spatial_unit_relation IS 'Stores non-hierarchical spatial-unit relationships, such as adjacency, overlap or other project-defined relations.';


--
-- Name: COLUMN junc_spatial_unit_relation.relationship_geom; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON COLUMN qld_ladm.junc_spatial_unit_relation.relationship_geom IS 'Optional geometry representing or supporting the relationship. It is not the primary spatial-unit geometry.';


--
-- Name: lookup_administrative_type_code; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.lookup_administrative_type_code (
    code text NOT NULL,
    name text NOT NULL,
    description text,
    is_active boolean DEFAULT true NOT NULL
);


--
-- Name: lookup_ba_unit_type; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.lookup_ba_unit_type (
    code text NOT NULL,
    name text NOT NULL,
    description text,
    is_active boolean DEFAULT true NOT NULL
);


--
-- Name: lookup_dimension_type; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.lookup_dimension_type (
    code text NOT NULL,
    name text NOT NULL,
    description text,
    is_active boolean DEFAULT true NOT NULL
);


--
-- Name: lookup_parcel_subtype; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.lookup_parcel_subtype (
    code text NOT NULL,
    name text NOT NULL,
    description text,
    is_active boolean DEFAULT true NOT NULL
);


--
-- Name: lookup_party_role_type; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.lookup_party_role_type (
    code text NOT NULL,
    name text NOT NULL,
    description text,
    is_active boolean DEFAULT true NOT NULL
);


--
-- Name: lookup_party_type; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.lookup_party_type (
    code text NOT NULL,
    name text NOT NULL,
    description text,
    is_active boolean DEFAULT true NOT NULL
);


--
-- Name: lookup_responsibility_type; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.lookup_responsibility_type (
    code text NOT NULL,
    name text NOT NULL,
    description text,
    is_active boolean DEFAULT true NOT NULL
);


--
-- Name: lookup_restriction_type; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.lookup_restriction_type (
    code text NOT NULL,
    name text NOT NULL,
    description text,
    is_active boolean DEFAULT true NOT NULL
);


--
-- Name: lookup_right_type; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.lookup_right_type (
    code text NOT NULL,
    name text NOT NULL,
    description text,
    is_active boolean DEFAULT true NOT NULL
);


--
-- Name: lookup_surface_relation_type; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.lookup_surface_relation_type (
    code text NOT NULL,
    name text NOT NULL,
    description text,
    is_active boolean DEFAULT true NOT NULL
);


--
-- Name: qld_la_address; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.qld_la_address (
    address_id uuid DEFAULT gen_random_uuid() NOT NULL,
    adrid text,
    unit_number text,
    street_number text,
    street_name text,
    street_type text,
    locality text,
    postcode text,
    state text DEFAULT 'QLD'::text,
    country text DEFAULT 'Australia'::text,
    full_address text,
    geom public.geometry(Point),
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE qld_la_address; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON TABLE qld_ladm.qld_la_address IS 'Implementation of ExtAddress as an entity table. ExtAddress is not a lookup table.';


--
-- Name: qld_la_admin_area; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.qld_la_admin_area (
    spatial_unit_id uuid NOT NULL,
    aid text,
    administrative_type_code text NOT NULL,
    parent_admin_area_spatial_unit_id uuid,
    description text,
    CONSTRAINT chk_qld_la_admin_area_no_self_parent CHECK (((parent_admin_area_spatial_unit_id IS NULL) OR (parent_admin_area_spatial_unit_id <> spatial_unit_id)))
);


--
-- Name: TABLE qld_la_admin_area; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON TABLE qld_ladm.qld_la_admin_area IS 'Subtype table implementing QLD_AdminArea. Inherited identifier, label, geometry, dimension, area, volume, reference point and lifespan attributes remain in qld_la_spatial_unit.';


--
-- Name: COLUMN qld_la_admin_area.parent_admin_area_spatial_unit_id; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON COLUMN qld_ladm.qld_la_admin_area.parent_admin_area_spatial_unit_id IS 'Optional single-parent hierarchy among QLD_AdminArea subtype records.';


--
-- Name: qld_la_ba_unit; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.qld_la_ba_unit (
    ba_unit_id uuid DEFAULT gen_random_uuid() NOT NULL,
    uid text NOT NULL,
    name text,
    ba_unit_type_code text NOT NULL,
    area_m2 numeric,
    surveyed boolean,
    volume_m3 numeric,
    description text,
    begin_lifespan_version timestamp with time zone DEFAULT now() NOT NULL,
    end_lifespan_version timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_qld_la_ba_unit_area CHECK (((area_m2 IS NULL) OR (area_m2 >= (0)::numeric))),
    CONSTRAINT chk_qld_la_ba_unit_lifespan CHECK (((end_lifespan_version IS NULL) OR (end_lifespan_version >= begin_lifespan_version))),
    CONSTRAINT chk_qld_la_ba_unit_volume CHECK (((volume_m3 IS NULL) OR (volume_m3 >= (0)::numeric)))
);


--
-- Name: TABLE qld_la_ba_unit; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON TABLE qld_ladm.qld_la_ba_unit IS 'Flattened implementation of LA_BAUnit and QLD_BAUnit. Detailed legal geometry is stored in qld_la_spatial_unit.geom.';


--
-- Name: qld_la_party; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.qld_la_party (
    party_id uuid DEFAULT gen_random_uuid() NOT NULL,
    pid text NOT NULL,
    name text,
    party_type_code text NOT NULL,
    description text,
    begin_lifespan_version timestamp with time zone DEFAULT now() NOT NULL,
    end_lifespan_version timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_qld_la_party_lifespan CHECK (((end_lifespan_version IS NULL) OR (end_lifespan_version >= begin_lifespan_version)))
);


--
-- Name: TABLE qld_la_party; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON TABLE qld_ladm.qld_la_party IS 'Implementation of LA_Party. pid is the stable LADM identifier; party_id identifies a specific database version row.';


--
-- Name: qld_la_rrr; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.qld_la_rrr (
    rrr_id uuid DEFAULT gen_random_uuid() NOT NULL,
    rid text NOT NULL,
    ba_unit_id uuid NOT NULL,
    party_id uuid,
    rrr_kind text NOT NULL,
    description text,
    share_check boolean,
    share_numerator integer,
    share_denominator integer,
    share_value numeric GENERATED ALWAYS AS (
CASE
    WHEN ((share_numerator IS NULL) OR (share_denominator IS NULL)) THEN NULL::numeric
    ELSE ((share_numerator)::numeric / (NULLIF(share_denominator, 0))::numeric)
END) STORED,
    time_spec tstzrange,
    begin_lifespan_version timestamp with time zone DEFAULT now() NOT NULL,
    end_lifespan_version timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_qld_la_rrr_kind CHECK ((rrr_kind = ANY (ARRAY['right'::text, 'restriction'::text, 'responsibility'::text]))),
    CONSTRAINT chk_qld_la_rrr_lifespan CHECK (((end_lifespan_version IS NULL) OR (end_lifespan_version >= begin_lifespan_version))),
    CONSTRAINT chk_qld_la_rrr_party_required_for_core_types CHECK (((rrr_kind = 'restriction'::text) OR (party_id IS NOT NULL))),
    CONSTRAINT chk_qld_la_rrr_share_check_requires_share CHECK (((share_check IS DISTINCT FROM true) OR ((share_numerator IS NOT NULL) AND (share_denominator IS NOT NULL)))),
    CONSTRAINT chk_qld_la_rrr_share_pair CHECK ((((share_numerator IS NULL) AND (share_denominator IS NULL)) OR ((share_numerator IS NOT NULL) AND (share_denominator IS NOT NULL) AND (share_numerator > 0) AND (share_denominator > 0) AND (share_numerator <= share_denominator))))
);


--
-- Name: TABLE qld_la_rrr; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON TABLE qld_ladm.qld_la_rrr IS 'Parent table implementing LA_RRR. Rights and responsibilities require a party. Restrictions may be party-neutral unless qld_la_rrr_restriction.party_required is true.';


--
-- Name: qld_la_rrr_responsibility; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.qld_la_rrr_responsibility (
    rrr_id uuid NOT NULL,
    responsibility_type_code text NOT NULL,
    notes text
);


--
-- Name: TABLE qld_la_rrr_responsibility; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON TABLE qld_ladm.qld_la_rrr_responsibility IS 'Subtype table implementing LA_Responsibility. The parent qld_la_rrr row must have rrr_kind = responsibility.';


--
-- Name: qld_la_rrr_restriction; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.qld_la_rrr_restriction (
    rrr_id uuid NOT NULL,
    restriction_type_code text NOT NULL,
    party_required boolean,
    area_m2 numeric,
    notes text,
    CONSTRAINT chk_qld_la_rrr_restriction_area CHECK (((area_m2 IS NULL) OR (area_m2 >= (0)::numeric)))
);


--
-- Name: TABLE qld_la_rrr_restriction; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON TABLE qld_ladm.qld_la_rrr_restriction IS 'Subtype table implementing LA_Restriction and the Queensland restriction-area extension.';


--
-- Name: qld_la_rrr_right; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.qld_la_rrr_right (
    rrr_id uuid NOT NULL,
    right_type_code text NOT NULL,
    notes text
);


--
-- Name: TABLE qld_la_rrr_right; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON TABLE qld_ladm.qld_la_rrr_right IS 'Subtype table implementing LA_Right. The parent qld_la_rrr row must have rrr_kind = right.';


--
-- Name: qld_la_spatial_unit; Type: TABLE; Schema: qld_ladm; Owner: -
--

CREATE TABLE qld_ladm.qld_la_spatial_unit (
    spatial_unit_id uuid DEFAULT gen_random_uuid() NOT NULL,
    suid text NOT NULL,
    label text,
    dimension_type_code text,
    surface_relation_type_code text,
    area_m2 numeric,
    volume_m3 numeric,
    reference_point public.geometry(Point),
    parcel_subtype_code text,
    parent_spatial_unit_id uuid,
    geom public.geometry,
    description text,
    begin_lifespan_version timestamp with time zone DEFAULT now() NOT NULL,
    end_lifespan_version timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_qld_la_spatial_unit_area CHECK (((area_m2 IS NULL) OR (area_m2 >= (0)::numeric))),
    CONSTRAINT chk_qld_la_spatial_unit_lifespan CHECK (((end_lifespan_version IS NULL) OR (end_lifespan_version >= begin_lifespan_version))),
    CONSTRAINT chk_qld_la_spatial_unit_no_self_parent CHECK (((parent_spatial_unit_id IS NULL) OR (parent_spatial_unit_id <> spatial_unit_id))),
    CONSTRAINT chk_qld_la_spatial_unit_volume CHECK (((volume_m3 IS NULL) OR (volume_m3 >= (0)::numeric)))
);


--
-- Name: TABLE qld_la_spatial_unit; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON TABLE qld_ladm.qld_la_spatial_unit IS 'Flattened implementation of LA_SpatialUnit and QLD_SpatialUnit. Store complete legal 2D or 3D geometry in geom when available.';


--
-- Name: COLUMN qld_la_spatial_unit.area_m2; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON COLUMN qld_ladm.qld_la_spatial_unit.area_m2 IS 'Simplified primary area value in square metres. LADM permits multiple area values; add a child table if multiple values must coexist.';


--
-- Name: COLUMN qld_la_spatial_unit.volume_m3; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON COLUMN qld_ladm.qld_la_spatial_unit.volume_m3 IS 'Simplified primary volume value in cubic metres. LADM permits multiple volume values; add a child table if multiple values must coexist.';


--
-- Name: COLUMN qld_la_spatial_unit.reference_point; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON COLUMN qld_ladm.qld_la_spatial_unit.reference_point IS 'Optional LA_SpatialUnit reference point.';


--
-- Name: COLUMN qld_la_spatial_unit.parent_spatial_unit_id; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON COLUMN qld_ladm.qld_la_spatial_unit.parent_spatial_unit_id IS 'Optional single-parent implementation of the spatial-unit hierarchy. Use junc_spatial_unit_relation for non-hierarchical relations.';


--
-- Name: COLUMN qld_la_spatial_unit.geom; Type: COMMENT; Schema: qld_ladm; Owner: -
--

COMMENT ON COLUMN qld_ladm.qld_la_spatial_unit.geom IS 'Complete legal spatial-unit geometry when available. Use Polygon/MultiPolygon for 2D or an appropriate PostGIS 3D geometry representation for legal volumes.';


--
-- Name: vw_ifc_space_mapping_summary; Type: VIEW; Schema: qld_ladm; Owner: -
--

CREATE VIEW qld_ladm.vw_ifc_space_mapping_summary AS
 SELECT ism.ifc_space_mapping_id,
    im.filename,
    im.ifc_schema,
    ism.ifc_space_global_id,
    ism.source_space_name,
    ism.source_space_long_name,
    ism.source_storey_name,
    ism.mapping_status,
    ism.mapping_confidence,
    su.spatial_unit_id,
    su.suid,
    su.label,
    su.parcel_subtype_code
   FROM ((qld_ladm.ifc_space_mapping ism
     JOIN qld_ladm.ifc_model im ON ((im.ifc_model_id = ism.ifc_model_id)))
     JOIN qld_ladm.qld_la_spatial_unit su ON ((su.spatial_unit_id = ism.spatial_unit_id)));


--
-- Name: vw_qld_la_admin_area_summary; Type: VIEW; Schema: qld_ladm; Owner: -
--

CREATE VIEW qld_ladm.vw_qld_la_admin_area_summary AS
 SELECT aa.spatial_unit_id,
    aa.aid,
    aa.administrative_type_code,
    aa.parent_admin_area_spatial_unit_id,
    su.suid,
    su.label,
    su.dimension_type_code,
    su.area_m2,
    su.volume_m3,
    su.geom,
    su.begin_lifespan_version,
    su.end_lifespan_version
   FROM (qld_ladm.qld_la_admin_area aa
     JOIN qld_ladm.qld_la_spatial_unit su ON ((su.spatial_unit_id = aa.spatial_unit_id)));


--
-- Name: vw_qld_la_ba_unit_spatial_unit_summary; Type: VIEW; Schema: qld_ladm; Owner: -
--

CREATE VIEW qld_ladm.vw_qld_la_ba_unit_spatial_unit_summary AS
 SELECT b.ba_unit_id,
    b.uid,
    b.name,
    count(bs.spatial_unit_id) AS linked_spatial_unit_count
   FROM (qld_ladm.qld_la_ba_unit b
     LEFT JOIN qld_ladm.junc_ba_unit_spatial_unit bs ON ((bs.ba_unit_id = b.ba_unit_id)))
  GROUP BY b.ba_unit_id, b.uid, b.name;


--
-- Name: vw_qld_la_restriction_party_requirement_issues; Type: VIEW; Schema: qld_ladm; Owner: -
--

CREATE VIEW qld_ladm.vw_qld_la_restriction_party_requirement_issues AS
 SELECT r.rrr_id,
    r.rid,
    rs.party_required,
    r.party_id
   FROM (qld_ladm.qld_la_rrr r
     JOIN qld_ladm.qld_la_rrr_restriction rs ON ((rs.rrr_id = r.rrr_id)))
  WHERE ((rs.party_required IS TRUE) AND (r.party_id IS NULL));


--
-- Name: vw_qld_la_rrr_share_sum_issues; Type: VIEW; Schema: qld_ladm; Owner: -
--

CREATE VIEW qld_ladm.vw_qld_la_rrr_share_sum_issues AS
 SELECT r.ba_unit_id,
    r.rrr_kind,
    COALESCE(rr.right_type_code, rs.restriction_type_code, rp.responsibility_type_code, '[missing subtype]'::text) AS rrr_type_code,
    count(*) AS checked_rrr_count,
    sum(r.share_value) AS total_share
   FROM (((qld_ladm.qld_la_rrr r
     LEFT JOIN qld_ladm.qld_la_rrr_right rr ON ((rr.rrr_id = r.rrr_id)))
     LEFT JOIN qld_ladm.qld_la_rrr_restriction rs ON ((rs.rrr_id = r.rrr_id)))
     LEFT JOIN qld_ladm.qld_la_rrr_responsibility rp ON ((rp.rrr_id = r.rrr_id)))
  WHERE (r.share_check IS TRUE)
  GROUP BY r.ba_unit_id, r.rrr_kind, COALESCE(rr.right_type_code, rs.restriction_type_code, rp.responsibility_type_code, '[missing subtype]'::text)
 HAVING (sum(r.share_value) IS DISTINCT FROM (1)::numeric);


--
-- Name: vw_qld_la_rrr_subtype_integrity; Type: VIEW; Schema: qld_ladm; Owner: -
--

CREATE VIEW qld_ladm.vw_qld_la_rrr_subtype_integrity AS
 SELECT r.rrr_id,
    r.rid,
    r.rrr_kind,
    (rr.rrr_id IS NOT NULL) AS has_right_subtype,
    (rs.rrr_id IS NOT NULL) AS has_restriction_subtype,
    (rp.rrr_id IS NOT NULL) AS has_responsibility_subtype,
    ((
        CASE
            WHEN (rr.rrr_id IS NOT NULL) THEN 1
            ELSE 0
        END +
        CASE
            WHEN (rs.rrr_id IS NOT NULL) THEN 1
            ELSE 0
        END) +
        CASE
            WHEN (rp.rrr_id IS NOT NULL) THEN 1
            ELSE 0
        END) AS subtype_count,
        CASE
            WHEN ((r.rrr_kind = 'right'::text) AND (rr.rrr_id IS NOT NULL) AND (rs.rrr_id IS NULL) AND (rp.rrr_id IS NULL)) THEN 'OK'::text
            WHEN ((r.rrr_kind = 'restriction'::text) AND (rr.rrr_id IS NULL) AND (rs.rrr_id IS NOT NULL) AND (rp.rrr_id IS NULL)) THEN 'OK'::text
            WHEN ((r.rrr_kind = 'responsibility'::text) AND (rr.rrr_id IS NULL) AND (rs.rrr_id IS NULL) AND (rp.rrr_id IS NOT NULL)) THEN 'OK'::text
            ELSE 'CHECK'::text
        END AS integrity_status
   FROM (((qld_ladm.qld_la_rrr r
     LEFT JOIN qld_ladm.qld_la_rrr_right rr ON ((rr.rrr_id = r.rrr_id)))
     LEFT JOIN qld_ladm.qld_la_rrr_restriction rs ON ((rs.rrr_id = r.rrr_id)))
     LEFT JOIN qld_ladm.qld_la_rrr_responsibility rp ON ((rp.rrr_id = r.rrr_id)));


--
-- Name: vw_qld_la_spatial_unit_summary; Type: VIEW; Schema: qld_ladm; Owner: -
--

CREATE VIEW qld_ladm.vw_qld_la_spatial_unit_summary AS
 SELECT spatial_unit_id,
    suid,
    label,
    dimension_type_code,
    parcel_subtype_code,
    parent_spatial_unit_id,
    area_m2 AS recorded_area_m2,
    volume_m3 AS recorded_volume_m3,
    public.st_geometrytype(geom) AS geometry_type,
    public.st_srid(geom) AS geometry_srid,
    public.st_isvalid(geom) AS geometry_is_valid,
        CASE
            WHEN (geom IS NULL) THEN NULL::double precision
            WHEN (public.geometrytype(geom) = ANY (ARRAY['POLYGON'::text, 'MULTIPOLYGON'::text])) THEN public.st_area(geom)
            ELSE NULL::double precision
        END AS computed_area_crs_units_squared,
        CASE
            WHEN (geom IS NULL) THEN NULL::double precision
            WHEN (public.geometrytype(geom) = ANY (ARRAY['POLYGON'::text, 'MULTIPOLYGON'::text])) THEN public.st_perimeter(geom)
            ELSE NULL::double precision
        END AS computed_perimeter_crs_units
   FROM qld_ladm.qld_la_spatial_unit su;


--
-- Name: vw_table_record_counts; Type: VIEW; Schema: qld_ladm; Owner: -
--

CREATE VIEW qld_ladm.vw_table_record_counts AS
 SELECT 'ifc_model'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.ifc_model
UNION ALL
 SELECT 'ifc_space_mapping'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.ifc_space_mapping
UNION ALL
 SELECT 'ifc_space_property'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.ifc_space_property
UNION ALL
 SELECT 'junc_ba_unit_spatial_unit'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.junc_ba_unit_spatial_unit
UNION ALL
 SELECT 'junc_party_ba_unit'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.junc_party_ba_unit
UNION ALL
 SELECT 'junc_party_party_role'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.junc_party_party_role
UNION ALL
 SELECT 'junc_spatial_unit_address'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.junc_spatial_unit_address
UNION ALL
 SELECT 'junc_spatial_unit_admin_area'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.junc_spatial_unit_admin_area
UNION ALL
 SELECT 'junc_spatial_unit_relation'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.junc_spatial_unit_relation
UNION ALL
 SELECT 'lookup_administrative_type_code'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.lookup_administrative_type_code
UNION ALL
 SELECT 'lookup_ba_unit_type'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.lookup_ba_unit_type
UNION ALL
 SELECT 'lookup_dimension_type'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.lookup_dimension_type
UNION ALL
 SELECT 'lookup_parcel_subtype'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.lookup_parcel_subtype
UNION ALL
 SELECT 'lookup_party_role_type'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.lookup_party_role_type
UNION ALL
 SELECT 'lookup_party_type'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.lookup_party_type
UNION ALL
 SELECT 'lookup_responsibility_type'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.lookup_responsibility_type
UNION ALL
 SELECT 'lookup_restriction_type'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.lookup_restriction_type
UNION ALL
 SELECT 'lookup_right_type'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.lookup_right_type
UNION ALL
 SELECT 'lookup_surface_relation_type'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.lookup_surface_relation_type
UNION ALL
 SELECT 'qld_la_address'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.qld_la_address
UNION ALL
 SELECT 'qld_la_admin_area'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.qld_la_admin_area
UNION ALL
 SELECT 'qld_la_ba_unit'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.qld_la_ba_unit
UNION ALL
 SELECT 'qld_la_party'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.qld_la_party
UNION ALL
 SELECT 'qld_la_rrr'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.qld_la_rrr
UNION ALL
 SELECT 'qld_la_rrr_responsibility'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.qld_la_rrr_responsibility
UNION ALL
 SELECT 'qld_la_rrr_restriction'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.qld_la_rrr_restriction
UNION ALL
 SELECT 'qld_la_rrr_right'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.qld_la_rrr_right
UNION ALL
 SELECT 'qld_la_spatial_unit'::text AS table_name,
    count(*) AS count
   FROM qld_ladm.qld_la_spatial_unit
  ORDER BY 2 DESC;


--
-- Name: ifc_model ifc_model_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.ifc_model
    ADD CONSTRAINT ifc_model_pkey PRIMARY KEY (ifc_model_id);


--
-- Name: ifc_space_mapping ifc_space_mapping_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.ifc_space_mapping
    ADD CONSTRAINT ifc_space_mapping_pkey PRIMARY KEY (ifc_space_mapping_id);


--
-- Name: ifc_space_property ifc_space_property_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.ifc_space_property
    ADD CONSTRAINT ifc_space_property_pkey PRIMARY KEY (ifc_space_property_id);


--
-- Name: junc_ba_unit_spatial_unit junc_ba_unit_spatial_unit_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.junc_ba_unit_spatial_unit
    ADD CONSTRAINT junc_ba_unit_spatial_unit_pkey PRIMARY KEY (ba_unit_id, spatial_unit_id);


--
-- Name: junc_party_ba_unit junc_party_ba_unit_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.junc_party_ba_unit
    ADD CONSTRAINT junc_party_ba_unit_pkey PRIMARY KEY (party_id, ba_unit_id);


--
-- Name: junc_party_party_role junc_party_party_role_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.junc_party_party_role
    ADD CONSTRAINT junc_party_party_role_pkey PRIMARY KEY (party_id, party_role_type_code);


--
-- Name: junc_spatial_unit_address junc_spatial_unit_address_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.junc_spatial_unit_address
    ADD CONSTRAINT junc_spatial_unit_address_pkey PRIMARY KEY (spatial_unit_id, address_id);


--
-- Name: junc_spatial_unit_admin_area junc_spatial_unit_admin_area_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.junc_spatial_unit_admin_area
    ADD CONSTRAINT junc_spatial_unit_admin_area_pkey PRIMARY KEY (spatial_unit_id, admin_area_spatial_unit_id);


--
-- Name: junc_spatial_unit_relation junc_spatial_unit_relation_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.junc_spatial_unit_relation
    ADD CONSTRAINT junc_spatial_unit_relation_pkey PRIMARY KEY (spatial_unit_relation_id);


--
-- Name: lookup_administrative_type_code lookup_administrative_type_code_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.lookup_administrative_type_code
    ADD CONSTRAINT lookup_administrative_type_code_pkey PRIMARY KEY (code);


--
-- Name: lookup_ba_unit_type lookup_ba_unit_type_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.lookup_ba_unit_type
    ADD CONSTRAINT lookup_ba_unit_type_pkey PRIMARY KEY (code);


--
-- Name: lookup_dimension_type lookup_dimension_type_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.lookup_dimension_type
    ADD CONSTRAINT lookup_dimension_type_pkey PRIMARY KEY (code);


--
-- Name: lookup_parcel_subtype lookup_parcel_subtype_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.lookup_parcel_subtype
    ADD CONSTRAINT lookup_parcel_subtype_pkey PRIMARY KEY (code);


--
-- Name: lookup_party_role_type lookup_party_role_type_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.lookup_party_role_type
    ADD CONSTRAINT lookup_party_role_type_pkey PRIMARY KEY (code);


--
-- Name: lookup_party_type lookup_party_type_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.lookup_party_type
    ADD CONSTRAINT lookup_party_type_pkey PRIMARY KEY (code);


--
-- Name: lookup_responsibility_type lookup_responsibility_type_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.lookup_responsibility_type
    ADD CONSTRAINT lookup_responsibility_type_pkey PRIMARY KEY (code);


--
-- Name: lookup_restriction_type lookup_restriction_type_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.lookup_restriction_type
    ADD CONSTRAINT lookup_restriction_type_pkey PRIMARY KEY (code);


--
-- Name: lookup_right_type lookup_right_type_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.lookup_right_type
    ADD CONSTRAINT lookup_right_type_pkey PRIMARY KEY (code);


--
-- Name: lookup_surface_relation_type lookup_surface_relation_type_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.lookup_surface_relation_type
    ADD CONSTRAINT lookup_surface_relation_type_pkey PRIMARY KEY (code);


--
-- Name: qld_la_address qld_la_address_adrid_key; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_address
    ADD CONSTRAINT qld_la_address_adrid_key UNIQUE (adrid);


--
-- Name: qld_la_address qld_la_address_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_address
    ADD CONSTRAINT qld_la_address_pkey PRIMARY KEY (address_id);


--
-- Name: qld_la_admin_area qld_la_admin_area_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_admin_area
    ADD CONSTRAINT qld_la_admin_area_pkey PRIMARY KEY (spatial_unit_id);


--
-- Name: qld_la_ba_unit qld_la_ba_unit_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_ba_unit
    ADD CONSTRAINT qld_la_ba_unit_pkey PRIMARY KEY (ba_unit_id);


--
-- Name: qld_la_party qld_la_party_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_party
    ADD CONSTRAINT qld_la_party_pkey PRIMARY KEY (party_id);


--
-- Name: qld_la_rrr qld_la_rrr_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_rrr
    ADD CONSTRAINT qld_la_rrr_pkey PRIMARY KEY (rrr_id);


--
-- Name: qld_la_rrr_responsibility qld_la_rrr_responsibility_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_rrr_responsibility
    ADD CONSTRAINT qld_la_rrr_responsibility_pkey PRIMARY KEY (rrr_id);


--
-- Name: qld_la_rrr_restriction qld_la_rrr_restriction_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_rrr_restriction
    ADD CONSTRAINT qld_la_rrr_restriction_pkey PRIMARY KEY (rrr_id);


--
-- Name: qld_la_rrr_right qld_la_rrr_right_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_rrr_right
    ADD CONSTRAINT qld_la_rrr_right_pkey PRIMARY KEY (rrr_id);


--
-- Name: qld_la_spatial_unit qld_la_spatial_unit_pkey; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_spatial_unit
    ADD CONSTRAINT qld_la_spatial_unit_pkey PRIMARY KEY (spatial_unit_id);


--
-- Name: ifc_model uq_ifc_model_file_hash; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.ifc_model
    ADD CONSTRAINT uq_ifc_model_file_hash UNIQUE (file_sha256);


--
-- Name: ifc_space_mapping uq_ifc_space_mapping; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.ifc_space_mapping
    ADD CONSTRAINT uq_ifc_space_mapping UNIQUE (ifc_model_id, ifc_space_global_id, spatial_unit_id);


--
-- Name: ifc_space_property uq_ifc_space_property; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.ifc_space_property
    ADD CONSTRAINT uq_ifc_space_property UNIQUE (ifc_model_id, ifc_space_global_id, property_set_name, property_name);


--
-- Name: junc_spatial_unit_relation uq_junc_spatial_unit_relation; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.junc_spatial_unit_relation
    ADD CONSTRAINT uq_junc_spatial_unit_relation UNIQUE (from_spatial_unit_id, to_spatial_unit_id, relation_kind, begin_lifespan_version);


--
-- Name: qld_la_ba_unit uq_qld_la_ba_unit_version; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_ba_unit
    ADD CONSTRAINT uq_qld_la_ba_unit_version UNIQUE (uid, begin_lifespan_version);


--
-- Name: qld_la_party uq_qld_la_party_version; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_party
    ADD CONSTRAINT uq_qld_la_party_version UNIQUE (pid, begin_lifespan_version);


--
-- Name: qld_la_rrr uq_qld_la_rrr_version; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_rrr
    ADD CONSTRAINT uq_qld_la_rrr_version UNIQUE (rid, begin_lifespan_version);


--
-- Name: qld_la_spatial_unit uq_qld_la_spatial_unit_version; Type: CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_spatial_unit
    ADD CONSTRAINT uq_qld_la_spatial_unit_version UNIQUE (suid, begin_lifespan_version);


--
-- Name: idx_ifc_space_mapping_model; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_ifc_space_mapping_model ON qld_ladm.ifc_space_mapping USING btree (ifc_model_id);


--
-- Name: idx_ifc_space_mapping_space_global_id; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_ifc_space_mapping_space_global_id ON qld_ladm.ifc_space_mapping USING btree (ifc_space_global_id);


--
-- Name: idx_ifc_space_mapping_spatial_unit; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_ifc_space_mapping_spatial_unit ON qld_ladm.ifc_space_mapping USING btree (spatial_unit_id);


--
-- Name: idx_junc_ba_unit_spatial_unit_spatial_unit; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_junc_ba_unit_spatial_unit_spatial_unit ON qld_ladm.junc_ba_unit_spatial_unit USING btree (spatial_unit_id);


--
-- Name: idx_junc_party_ba_unit_ba_unit; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_junc_party_ba_unit_ba_unit ON qld_ladm.junc_party_ba_unit USING btree (ba_unit_id);


--
-- Name: idx_junc_party_party_role_role; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_junc_party_party_role_role ON qld_ladm.junc_party_party_role USING btree (party_role_type_code);


--
-- Name: idx_junc_spatial_unit_address_address; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_junc_spatial_unit_address_address ON qld_ladm.junc_spatial_unit_address USING btree (address_id);


--
-- Name: idx_junc_spatial_unit_admin_area_admin; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_junc_spatial_unit_admin_area_admin ON qld_ladm.junc_spatial_unit_admin_area USING btree (admin_area_spatial_unit_id);


--
-- Name: idx_junc_spatial_unit_relation_from; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_junc_spatial_unit_relation_from ON qld_ladm.junc_spatial_unit_relation USING btree (from_spatial_unit_id);


--
-- Name: idx_junc_spatial_unit_relation_geom_gist; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_junc_spatial_unit_relation_geom_gist ON qld_ladm.junc_spatial_unit_relation USING gist (relationship_geom);


--
-- Name: idx_junc_spatial_unit_relation_to; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_junc_spatial_unit_relation_to ON qld_ladm.junc_spatial_unit_relation USING btree (to_spatial_unit_id);


--
-- Name: idx_qld_la_address_geom_gist; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_qld_la_address_geom_gist ON qld_ladm.qld_la_address USING gist (geom);


--
-- Name: idx_qld_la_admin_area_aid; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_qld_la_admin_area_aid ON qld_ladm.qld_la_admin_area USING btree (aid);


--
-- Name: idx_qld_la_admin_area_parent; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_qld_la_admin_area_parent ON qld_ladm.qld_la_admin_area USING btree (parent_admin_area_spatial_unit_id);


--
-- Name: idx_qld_la_admin_area_type; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_qld_la_admin_area_type ON qld_ladm.qld_la_admin_area USING btree (administrative_type_code);


--
-- Name: idx_qld_la_ba_unit_type; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_qld_la_ba_unit_type ON qld_ladm.qld_la_ba_unit USING btree (ba_unit_type_code);


--
-- Name: idx_qld_la_party_party_type; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_qld_la_party_party_type ON qld_ladm.qld_la_party USING btree (party_type_code);


--
-- Name: idx_qld_la_rrr_ba_unit; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_qld_la_rrr_ba_unit ON qld_ladm.qld_la_rrr USING btree (ba_unit_id);


--
-- Name: idx_qld_la_rrr_kind; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_qld_la_rrr_kind ON qld_ladm.qld_la_rrr USING btree (rrr_kind);


--
-- Name: idx_qld_la_rrr_party; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_qld_la_rrr_party ON qld_ladm.qld_la_rrr USING btree (party_id);


--
-- Name: idx_qld_la_spatial_unit_dimension; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_qld_la_spatial_unit_dimension ON qld_ladm.qld_la_spatial_unit USING btree (dimension_type_code);


--
-- Name: idx_qld_la_spatial_unit_geom_gist; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_qld_la_spatial_unit_geom_gist ON qld_ladm.qld_la_spatial_unit USING gist (geom);


--
-- Name: idx_qld_la_spatial_unit_parcel_subtype; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_qld_la_spatial_unit_parcel_subtype ON qld_ladm.qld_la_spatial_unit USING btree (parcel_subtype_code);


--
-- Name: idx_qld_la_spatial_unit_parent; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_qld_la_spatial_unit_parent ON qld_ladm.qld_la_spatial_unit USING btree (parent_spatial_unit_id);


--
-- Name: idx_qld_la_spatial_unit_reference_point_gist; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE INDEX idx_qld_la_spatial_unit_reference_point_gist ON qld_ladm.qld_la_spatial_unit USING gist (reference_point);


--
-- Name: uq_qld_la_ba_unit_current; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE UNIQUE INDEX uq_qld_la_ba_unit_current ON qld_ladm.qld_la_ba_unit USING btree (uid) WHERE (end_lifespan_version IS NULL);


--
-- Name: uq_qld_la_party_current; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE UNIQUE INDEX uq_qld_la_party_current ON qld_ladm.qld_la_party USING btree (pid) WHERE (end_lifespan_version IS NULL);


--
-- Name: uq_qld_la_rrr_current; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE UNIQUE INDEX uq_qld_la_rrr_current ON qld_ladm.qld_la_rrr USING btree (rid) WHERE (end_lifespan_version IS NULL);


--
-- Name: uq_qld_la_spatial_unit_current; Type: INDEX; Schema: qld_ladm; Owner: -
--

CREATE UNIQUE INDEX uq_qld_la_spatial_unit_current ON qld_ladm.qld_la_spatial_unit USING btree (suid) WHERE (end_lifespan_version IS NULL);


--
-- Name: ifc_space_mapping trg_ifc_space_mapping_updated_at; Type: TRIGGER; Schema: qld_ladm; Owner: -
--

CREATE TRIGGER trg_ifc_space_mapping_updated_at BEFORE UPDATE ON qld_ladm.ifc_space_mapping FOR EACH ROW EXECUTE FUNCTION qld_ladm.set_updated_at();


--
-- Name: junc_spatial_unit_relation trg_junc_spatial_unit_relation_updated_at; Type: TRIGGER; Schema: qld_ladm; Owner: -
--

CREATE TRIGGER trg_junc_spatial_unit_relation_updated_at BEFORE UPDATE ON qld_ladm.junc_spatial_unit_relation FOR EACH ROW EXECUTE FUNCTION qld_ladm.set_updated_at();


--
-- Name: qld_la_address trg_qld_la_address_updated_at; Type: TRIGGER; Schema: qld_ladm; Owner: -
--

CREATE TRIGGER trg_qld_la_address_updated_at BEFORE UPDATE ON qld_ladm.qld_la_address FOR EACH ROW EXECUTE FUNCTION qld_ladm.set_updated_at();


--
-- Name: qld_la_ba_unit trg_qld_la_ba_unit_updated_at; Type: TRIGGER; Schema: qld_ladm; Owner: -
--

CREATE TRIGGER trg_qld_la_ba_unit_updated_at BEFORE UPDATE ON qld_ladm.qld_la_ba_unit FOR EACH ROW EXECUTE FUNCTION qld_ladm.set_updated_at();


--
-- Name: qld_la_party trg_qld_la_party_updated_at; Type: TRIGGER; Schema: qld_ladm; Owner: -
--

CREATE TRIGGER trg_qld_la_party_updated_at BEFORE UPDATE ON qld_ladm.qld_la_party FOR EACH ROW EXECUTE FUNCTION qld_ladm.set_updated_at();


--
-- Name: qld_la_rrr trg_qld_la_prevent_rrr_kind_change; Type: TRIGGER; Schema: qld_ladm; Owner: -
--

CREATE TRIGGER trg_qld_la_prevent_rrr_kind_change BEFORE UPDATE OF rrr_kind ON qld_ladm.qld_la_rrr FOR EACH ROW EXECUTE FUNCTION qld_ladm.prevent_rrr_kind_change();


--
-- Name: qld_la_rrr_restriction trg_qld_la_restriction_party_required; Type: TRIGGER; Schema: qld_ladm; Owner: -
--

CREATE TRIGGER trg_qld_la_restriction_party_required BEFORE INSERT OR UPDATE ON qld_ladm.qld_la_rrr_restriction FOR EACH ROW EXECUTE FUNCTION qld_ladm.enforce_restriction_party_required();


--
-- Name: qld_la_rrr trg_qld_la_rrr_party_requirement; Type: TRIGGER; Schema: qld_ladm; Owner: -
--

CREATE TRIGGER trg_qld_la_rrr_party_requirement BEFORE INSERT OR UPDATE ON qld_ladm.qld_la_rrr FOR EACH ROW EXECUTE FUNCTION qld_ladm.enforce_rrr_party_requirement_on_update();


--
-- Name: qld_la_rrr_responsibility trg_qld_la_rrr_responsibility_kind; Type: TRIGGER; Schema: qld_ladm; Owner: -
--

CREATE TRIGGER trg_qld_la_rrr_responsibility_kind BEFORE INSERT OR UPDATE ON qld_ladm.qld_la_rrr_responsibility FOR EACH ROW EXECUTE FUNCTION qld_ladm.enforce_rrr_subtype_kind();


--
-- Name: qld_la_rrr_restriction trg_qld_la_rrr_restriction_kind; Type: TRIGGER; Schema: qld_ladm; Owner: -
--

CREATE TRIGGER trg_qld_la_rrr_restriction_kind BEFORE INSERT OR UPDATE ON qld_ladm.qld_la_rrr_restriction FOR EACH ROW EXECUTE FUNCTION qld_ladm.enforce_rrr_subtype_kind();


--
-- Name: qld_la_rrr_right trg_qld_la_rrr_right_kind; Type: TRIGGER; Schema: qld_ladm; Owner: -
--

CREATE TRIGGER trg_qld_la_rrr_right_kind BEFORE INSERT OR UPDATE ON qld_ladm.qld_la_rrr_right FOR EACH ROW EXECUTE FUNCTION qld_ladm.enforce_rrr_subtype_kind();


--
-- Name: qld_la_rrr trg_qld_la_rrr_updated_at; Type: TRIGGER; Schema: qld_ladm; Owner: -
--

CREATE TRIGGER trg_qld_la_rrr_updated_at BEFORE UPDATE ON qld_ladm.qld_la_rrr FOR EACH ROW EXECUTE FUNCTION qld_ladm.set_updated_at();


--
-- Name: qld_la_spatial_unit trg_qld_la_spatial_unit_updated_at; Type: TRIGGER; Schema: qld_ladm; Owner: -
--

CREATE TRIGGER trg_qld_la_spatial_unit_updated_at BEFORE UPDATE ON qld_ladm.qld_la_spatial_unit FOR EACH ROW EXECUTE FUNCTION qld_ladm.set_updated_at();


--
-- Name: ifc_space_mapping ifc_space_mapping_ifc_model_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.ifc_space_mapping
    ADD CONSTRAINT ifc_space_mapping_ifc_model_id_fkey FOREIGN KEY (ifc_model_id) REFERENCES qld_ladm.ifc_model(ifc_model_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: ifc_space_mapping ifc_space_mapping_spatial_unit_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.ifc_space_mapping
    ADD CONSTRAINT ifc_space_mapping_spatial_unit_id_fkey FOREIGN KEY (spatial_unit_id) REFERENCES qld_ladm.qld_la_spatial_unit(spatial_unit_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: ifc_space_property ifc_space_property_ifc_model_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.ifc_space_property
    ADD CONSTRAINT ifc_space_property_ifc_model_id_fkey FOREIGN KEY (ifc_model_id) REFERENCES qld_ladm.ifc_model(ifc_model_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: junc_ba_unit_spatial_unit junc_ba_unit_spatial_unit_ba_unit_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.junc_ba_unit_spatial_unit
    ADD CONSTRAINT junc_ba_unit_spatial_unit_ba_unit_id_fkey FOREIGN KEY (ba_unit_id) REFERENCES qld_ladm.qld_la_ba_unit(ba_unit_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: junc_ba_unit_spatial_unit junc_ba_unit_spatial_unit_spatial_unit_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.junc_ba_unit_spatial_unit
    ADD CONSTRAINT junc_ba_unit_spatial_unit_spatial_unit_id_fkey FOREIGN KEY (spatial_unit_id) REFERENCES qld_ladm.qld_la_spatial_unit(spatial_unit_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: junc_party_ba_unit junc_party_ba_unit_ba_unit_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.junc_party_ba_unit
    ADD CONSTRAINT junc_party_ba_unit_ba_unit_id_fkey FOREIGN KEY (ba_unit_id) REFERENCES qld_ladm.qld_la_ba_unit(ba_unit_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: junc_party_ba_unit junc_party_ba_unit_party_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.junc_party_ba_unit
    ADD CONSTRAINT junc_party_ba_unit_party_id_fkey FOREIGN KEY (party_id) REFERENCES qld_ladm.qld_la_party(party_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: junc_party_party_role junc_party_party_role_party_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.junc_party_party_role
    ADD CONSTRAINT junc_party_party_role_party_id_fkey FOREIGN KEY (party_id) REFERENCES qld_ladm.qld_la_party(party_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: junc_party_party_role junc_party_party_role_party_role_type_code_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.junc_party_party_role
    ADD CONSTRAINT junc_party_party_role_party_role_type_code_fkey FOREIGN KEY (party_role_type_code) REFERENCES qld_ladm.lookup_party_role_type(code) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: junc_spatial_unit_address junc_spatial_unit_address_address_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.junc_spatial_unit_address
    ADD CONSTRAINT junc_spatial_unit_address_address_id_fkey FOREIGN KEY (address_id) REFERENCES qld_ladm.qld_la_address(address_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: junc_spatial_unit_address junc_spatial_unit_address_spatial_unit_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.junc_spatial_unit_address
    ADD CONSTRAINT junc_spatial_unit_address_spatial_unit_id_fkey FOREIGN KEY (spatial_unit_id) REFERENCES qld_ladm.qld_la_spatial_unit(spatial_unit_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: junc_spatial_unit_admin_area junc_spatial_unit_admin_area_admin_area_spatial_unit_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.junc_spatial_unit_admin_area
    ADD CONSTRAINT junc_spatial_unit_admin_area_admin_area_spatial_unit_id_fkey FOREIGN KEY (admin_area_spatial_unit_id) REFERENCES qld_ladm.qld_la_admin_area(spatial_unit_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: junc_spatial_unit_admin_area junc_spatial_unit_admin_area_spatial_unit_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.junc_spatial_unit_admin_area
    ADD CONSTRAINT junc_spatial_unit_admin_area_spatial_unit_id_fkey FOREIGN KEY (spatial_unit_id) REFERENCES qld_ladm.qld_la_spatial_unit(spatial_unit_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: junc_spatial_unit_relation junc_spatial_unit_relation_from_spatial_unit_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.junc_spatial_unit_relation
    ADD CONSTRAINT junc_spatial_unit_relation_from_spatial_unit_id_fkey FOREIGN KEY (from_spatial_unit_id) REFERENCES qld_ladm.qld_la_spatial_unit(spatial_unit_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: junc_spatial_unit_relation junc_spatial_unit_relation_to_spatial_unit_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.junc_spatial_unit_relation
    ADD CONSTRAINT junc_spatial_unit_relation_to_spatial_unit_id_fkey FOREIGN KEY (to_spatial_unit_id) REFERENCES qld_ladm.qld_la_spatial_unit(spatial_unit_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: qld_la_admin_area qld_la_admin_area_administrative_type_code_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_admin_area
    ADD CONSTRAINT qld_la_admin_area_administrative_type_code_fkey FOREIGN KEY (administrative_type_code) REFERENCES qld_ladm.lookup_administrative_type_code(code);


--
-- Name: qld_la_admin_area qld_la_admin_area_parent_admin_area_spatial_unit_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_admin_area
    ADD CONSTRAINT qld_la_admin_area_parent_admin_area_spatial_unit_id_fkey FOREIGN KEY (parent_admin_area_spatial_unit_id) REFERENCES qld_ladm.qld_la_admin_area(spatial_unit_id) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: qld_la_admin_area qld_la_admin_area_spatial_unit_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_admin_area
    ADD CONSTRAINT qld_la_admin_area_spatial_unit_id_fkey FOREIGN KEY (spatial_unit_id) REFERENCES qld_ladm.qld_la_spatial_unit(spatial_unit_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: qld_la_ba_unit qld_la_ba_unit_ba_unit_type_code_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_ba_unit
    ADD CONSTRAINT qld_la_ba_unit_ba_unit_type_code_fkey FOREIGN KEY (ba_unit_type_code) REFERENCES qld_ladm.lookup_ba_unit_type(code);


--
-- Name: qld_la_party qld_la_party_party_type_code_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_party
    ADD CONSTRAINT qld_la_party_party_type_code_fkey FOREIGN KEY (party_type_code) REFERENCES qld_ladm.lookup_party_type(code);


--
-- Name: qld_la_rrr qld_la_rrr_ba_unit_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_rrr
    ADD CONSTRAINT qld_la_rrr_ba_unit_id_fkey FOREIGN KEY (ba_unit_id) REFERENCES qld_ladm.qld_la_ba_unit(ba_unit_id) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: qld_la_rrr qld_la_rrr_party_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_rrr
    ADD CONSTRAINT qld_la_rrr_party_id_fkey FOREIGN KEY (party_id) REFERENCES qld_ladm.qld_la_party(party_id) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: qld_la_rrr_responsibility qld_la_rrr_responsibility_responsibility_type_code_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_rrr_responsibility
    ADD CONSTRAINT qld_la_rrr_responsibility_responsibility_type_code_fkey FOREIGN KEY (responsibility_type_code) REFERENCES qld_ladm.lookup_responsibility_type(code);


--
-- Name: qld_la_rrr_responsibility qld_la_rrr_responsibility_rrr_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_rrr_responsibility
    ADD CONSTRAINT qld_la_rrr_responsibility_rrr_id_fkey FOREIGN KEY (rrr_id) REFERENCES qld_ladm.qld_la_rrr(rrr_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: qld_la_rrr_restriction qld_la_rrr_restriction_restriction_type_code_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_rrr_restriction
    ADD CONSTRAINT qld_la_rrr_restriction_restriction_type_code_fkey FOREIGN KEY (restriction_type_code) REFERENCES qld_ladm.lookup_restriction_type(code);


--
-- Name: qld_la_rrr_restriction qld_la_rrr_restriction_rrr_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_rrr_restriction
    ADD CONSTRAINT qld_la_rrr_restriction_rrr_id_fkey FOREIGN KEY (rrr_id) REFERENCES qld_ladm.qld_la_rrr(rrr_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: qld_la_rrr_right qld_la_rrr_right_right_type_code_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_rrr_right
    ADD CONSTRAINT qld_la_rrr_right_right_type_code_fkey FOREIGN KEY (right_type_code) REFERENCES qld_ladm.lookup_right_type(code);


--
-- Name: qld_la_rrr_right qld_la_rrr_right_rrr_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_rrr_right
    ADD CONSTRAINT qld_la_rrr_right_rrr_id_fkey FOREIGN KEY (rrr_id) REFERENCES qld_ladm.qld_la_rrr(rrr_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: qld_la_spatial_unit qld_la_spatial_unit_dimension_type_code_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_spatial_unit
    ADD CONSTRAINT qld_la_spatial_unit_dimension_type_code_fkey FOREIGN KEY (dimension_type_code) REFERENCES qld_ladm.lookup_dimension_type(code);


--
-- Name: qld_la_spatial_unit qld_la_spatial_unit_parcel_subtype_code_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_spatial_unit
    ADD CONSTRAINT qld_la_spatial_unit_parcel_subtype_code_fkey FOREIGN KEY (parcel_subtype_code) REFERENCES qld_ladm.lookup_parcel_subtype(code);


--
-- Name: qld_la_spatial_unit qld_la_spatial_unit_parent_spatial_unit_id_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_spatial_unit
    ADD CONSTRAINT qld_la_spatial_unit_parent_spatial_unit_id_fkey FOREIGN KEY (parent_spatial_unit_id) REFERENCES qld_ladm.qld_la_spatial_unit(spatial_unit_id) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: qld_la_spatial_unit qld_la_spatial_unit_surface_relation_type_code_fkey; Type: FK CONSTRAINT; Schema: qld_ladm; Owner: -
--

ALTER TABLE ONLY qld_ladm.qld_la_spatial_unit
    ADD CONSTRAINT qld_la_spatial_unit_surface_relation_type_code_fkey FOREIGN KEY (surface_relation_type_code) REFERENCES qld_ladm.lookup_surface_relation_type(code);


--
-- PostgreSQL database dump complete
--

\unrestrict fCyaxch3eNR1QU0adqrGXUoA3kvA4evxp5VKczgUi23VJkgQAIujA0odMbkc8b6

