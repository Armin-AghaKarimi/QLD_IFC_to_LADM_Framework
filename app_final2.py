import os
import re
import json
import uuid
import shutil
import hashlib
import subprocess
import threading
import time
from pathlib import Path
from functools import partial
from http.server import ThreadingHTTPServer, SimpleHTTPRequestHandler

import streamlit as st
import streamlit.components.v1 as components
import pandas as pd

import ifcopenshell
import ifcopenshell.geom
import ifcopenshell.util.element

import psycopg2
from psycopg2 import sql
from psycopg2.extras import Json


# ------------------------------------------------------------
# Streamlit page setup
# ------------------------------------------------------------
st.set_page_config(
    page_title="QLD IFC-to-LADM",
    page_icon="🏢",
    layout="wide"
)


st.markdown(
    """
    <style>
    /* Shared card styling */
    .st-key-conversion_card,
    .st-key-sql_card {
        padding: 1.6rem;
        border-radius: 16px;
        border: 1px solid rgba(49, 51, 63, 0.15);
        box-shadow: 0 4px 14px rgba(0, 0, 0, 0.08);
        margin-bottom: 1rem;
        min-height: 245px;
    }

    /* Conversion card background */
    .st-key-conversion_card {
        background: linear-gradient(
            135deg,
            #eef7ff 0%,
            #f8fbff 100%
        );
        border-left: 6px solid #1976d2;
    }

    /* SQL card background */
    .st-key-sql_card {
        background: linear-gradient(
            135deg,
            #f1f8f4 0%,
            #fbfdfb 100%
        );
        border-left: 6px solid #2e7d32;
    }

    /* Remove extra space above headings */
    .st-key-conversion_card h3,
    .st-key-sql_card h3 {
        margin-top: 0;
        margin-bottom: 0.5rem;
    }

    /* Subtitle appearance */
    .prototype-subtitle {
        font-size: 0.98rem;
        line-height: 1.6;
        color: #4b5563;
        margin-bottom: 1.2rem;
    }

    /* Rounded buttons */
    .st-key-conversion_card button,
    .st-key-sql_card button {
        border-radius: 9px;
        font-weight: 600;
    }
    </style>
    """,
    unsafe_allow_html=True
)

st.markdown(
    """
    <style>
    /* SQL editor panel */
    .st-key-sql_editor_panel {
        background: linear-gradient(135deg, #f8fafc 0%, #eef4f8 100%);
        border: 1px solid #d8e2ea;
        border-left: 5px solid #2e7d32;
        border-radius: 14px;
        padding: 1.3rem 1.4rem 1.1rem 1.4rem;
        margin-top: 1rem;
        margin-bottom: 1rem;
        box-shadow: 0 4px 14px rgba(15, 23, 42, 0.06);
    }

    /* SQL editor title */
    .sql-editor-title {
        font-size: 1.1rem;
        font-weight: 700;
        color: #1f2937;
        margin-bottom: 0.25rem;
    }

    /* SQL editor description */
    .sql-editor-description {
        font-size: 0.9rem;
        color: #64748b;
        margin-bottom: 0.8rem;
    }

    /* Text area */
    .st-key-sql_editor_panel [data-testid="stTextArea"] textarea {
        background-color: #ffffff;
        border: 1px solid #cbd5e1;
        border-radius: 10px;
        padding: 1rem;
        font-family: "Consolas", "Courier New", monospace;
        font-size: 0.92rem;
        line-height: 1.55;
        color: #1e293b;
    }

    /* Text area focus */
    .st-key-sql_editor_panel [data-testid="stTextArea"] textarea:focus {
        border-color: #2e7d32;
        box-shadow: 0 0 0 2px rgba(46, 125, 50, 0.15);
    }
    </style>
    """,
    unsafe_allow_html=True
)


st.title("🏢 Queensland IFC-to-LADM Transformation Platform")
st.caption(
    "Upload an IFC file, converts the data and populate the Queensland LADM schema, convert the geometry to 3D Tiles,"
    " and visualise the result in CesiumJS."
)
st.divider()

# ------------------------------------------------------------
# Sidebar configuration
# ------------------------------------------------------------
st.sidebar.header("Database Settings")

DB_CONFIG = {
    "dbname": st.sidebar.text_input("Database name", value="ladm"),
    "user": st.sidebar.text_input("User", value="postgres"),
    "password": st.sidebar.text_input("Password", value=os.environ.get("PGPASSWORD", ""), type="password"),
    "host": st.sidebar.text_input("Host", value="localhost"),
    "port": st.sidebar.text_input("Port", value="5432"),
}

SRID = st.sidebar.number_input(
    "Geometry SRID",
    min_value=1,
    value=7856,
    step=1,
    help="Use the correct CRS for your IFC/georeferenced data. 7856 is only a placeholder."
)

st.sidebar.header("Conversion Settings")



OUTPUT_ROOT = Path(
    st.sidebar.text_input(
        "Output root folder for 3D Tiles",
        value=str(Path(__file__).resolve().parent / "outputs")
    )
)




# ------------------------------------------------------------
# Utility functions
# ------------------------------------------------------------
def safe_table_name(filename: str, prefix: str = "ifc_spaces") -> str:
    """Creates a safe PostgreSQL table name from the uploaded IFC filename."""
    base = Path(filename).stem.lower()
    base = re.sub(r"[^a-z0-9_]+", "_", base)
    base = re.sub(r"^[^a-z_]+", "", base)

    if not base:
        base = "model"

    suffix = uuid.uuid4().hex[:8]
    name = f"{prefix}_{base[:30]}_{suffix}"
    return name[:60]


def connect_db():
    return psycopg2.connect(**DB_CONFIG)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def normalise_code(value: str | None) -> str | None:
    if value is None:
        return None
    value = value.strip()
    return value or None


def clean_psets_for_json(psets: dict) -> dict:
    """Make IFC property sets JSON serialisable."""
    return json.loads(json.dumps(psets or {}, default=str))


def psets_to_description(psets: dict) -> str:
    """Store property-set content as JSON text in qld_la_spatial_unit.description."""
    return json.dumps(clean_psets_for_json(psets), ensure_ascii=False, sort_keys=True)


def get_ifc_attr(entity, attr_name: str):
    try:
        return getattr(entity, attr_name)
    except Exception:
        return None


def setup_database(cursor, table_name: str, srid: int):
    """
    Creates a clean public working table for uploaded IFC spaces.
    The LADM population is handled separately in qld_ladm.* tables.
    """
    cursor.execute(
        sql.SQL(
            """
            CREATE EXTENSION IF NOT EXISTS postgis;

            DROP TABLE IF EXISTS public.{table_name};

            CREATE TABLE public.{table_name} (
                global_id VARCHAR(22) PRIMARY KEY,
                name TEXT,
                long_name TEXT,
                properties JSONB,
                geom GEOMETRY(PolyhedralSurfaceZ, {srid})
            );
            """
        ).format(
            table_name=sql.Identifier(table_name),
            srid=sql.Literal(int(srid))
        )
    )


def ensure_lookup_code(cursor, table_name: str, code: str | None, name: str, description: str) -> str | None:
    """
    Ensures a code exists in one of the qld_ladm.lookup_* tables.
    This inserts lookup rows only; it does not alter the schema.
    """
    code = normalise_code(code)
    if code is None:
        return None

    cursor.execute(
        sql.SQL(
            """
            INSERT INTO qld_ladm.{table_name}
                (code, name, description, is_active)
            VALUES
                (%s, %s, %s, true)
            ON CONFLICT (code) DO UPDATE
            SET
                name = EXCLUDED.name,
                description = EXCLUDED.description,
                is_active = true
            RETURNING code;
            """
        ).format(table_name=sql.Identifier(table_name)),
        (code, name, description)
    )
    return cursor.fetchone()[0]



def ensure_static_ladm_lookup_values(cursor) -> dict:
    """Ensures lookup codes required across the IFC-to-LADM import exist."""
    dimension_type_code = ensure_lookup_code(
        cursor,
        "lookup_dimension_type",
        "3D",
        "3D",
        "Three-dimensional spatial unit derived from IFC IfcSpace geometry."
    )

    surface_relation_type_code = ensure_lookup_code(
        cursor,
        "lookup_surface_relation_type",
        "Interior",
        "Interior",
        "Interior or enclosed volume represented by an IFC IfcSpace."
    )

    parcel_subtype_code = ensure_lookup_code(
        cursor,
        "lookup_parcel_subtype",
        "Property",
        "Property",
        "Parcel subtype used for IFC-derived property spatial units."
    )

    # IFC normally does not contain authoritative ownership-party information.
    # Therefore, the importer creates an explicitly provisional/unspecified party,
    # rather than falsely asserting that the party is a known natural person.
    party_type_code = ensure_lookup_code(
        cursor,
        "lookup_party_type",
        "Unspecified",
        "Unspecified party",
        "Provisional party used when the IFC model does not identify an authoritative owner."
    )

    party_role_type_code = ensure_lookup_code(
        cursor,
        "lookup_party_role_type",
        "Owner",
        "Owner",
        "Party role used for ownership rights."
    )

    right_type_code = ensure_lookup_code(
        cursor,
        "lookup_right_type",
        "Ownership",
        "Ownership",
        "Ownership right associated with a BA unit."
    )

    required = {
        "dimension_type_code": dimension_type_code,
        "surface_relation_type_code": surface_relation_type_code,
        "parcel_subtype_code": parcel_subtype_code,
        "party_type_code": party_type_code,
        "party_role_type_code": party_role_type_code,
        "right_type_code": right_type_code,
    }

    missing = [key for key, value in required.items() if not value]
    if missing:
        raise ValueError(f"Missing required LADM lookup codes: {', '.join(missing)}")

    return required


def ba_unit_type_code_for_zone(cursor, zone_record: dict, is_fallback: bool = False) -> str:
    """
    Returns a semantic BA-unit type instead of creating a different lookup code
    for every zone index.

    The supplied IFC uses LOT... names for lots and COMMON PROPERTY... names for
    common property. Other zone names are retained as generic IFC-zone BA units.
    """
    if is_fallback:
        code = "IFCUnzoned"
        name = "Unzoned IFC spatial-unit collection"
        description = (
            "Non-authoritative fallback BA-unit type for IfcSpace records that are "
            "not assigned to an IfcZone."
        )
    else:
        zone_name = str(zone_record.get("name") or zone_record.get("long_name") or "").strip()
        normalised_name = re.sub(r"\s+", " ", zone_name).upper()

        if "COMMON PROPERTY" in normalised_name or re.match(r"^CP(?:\b|\d)", normalised_name):
            code = "CommonProperty"
            name = "Common property"
            description = "BA unit derived from an IFC zone representing common property."
        elif re.match(r"^LOT(?:\b|\d)", normalised_name):
            code = "Lot"
            name = "Lot"
            description = "BA unit derived from an IFC zone representing a lot."
        else:
            code = "IFCZone"
            name = "IFC zone-derived BA unit"
            description = "Generic BA unit derived from an IFC IfcZone."

    return ensure_lookup_code(
        cursor,
        "lookup_ba_unit_type",
        code,
        name,
        description,
    )


# ------------------------------------------------------------
# IFC geometry and grouping helpers
# ------------------------------------------------------------
def extract_geometry_wkt(space, geom_settings):
    """Extracts 3D geometry from an IfcSpace and converts it to PolyhedralSurfaceZ WKT."""
    if not get_ifc_attr(space, "Representation"):
        return None

    try:
        shape = ifcopenshell.geom.create_shape(geom_settings, space)
        verts = shape.geometry.verts
        faces = shape.geometry.faces

        if not verts or not faces:
            return None

        v_list = [
            (verts[i], verts[i + 1], verts[i + 2])
            for i in range(0, len(verts), 3)
        ]

        f_list = [
            (faces[i], faces[i + 1], faces[i + 2])
            for i in range(0, len(faces), 3)
        ]

        polygons = []
        for f in f_list:
            p1 = v_list[f[0]]
            p2 = v_list[f[1]]
            p3 = v_list[f[2]]

            poly = (
                f"(({p1[0]} {p1[1]} {p1[2]}, "
                f"{p2[0]} {p2[1]} {p2[2]}, "
                f"{p3[0]} {p3[1]} {p3[2]}, "
                f"{p1[0]} {p1[1]} {p1[2]}))"
            )
            polygons.append(poly)

        return f"POLYHEDRALSURFACE Z ({', '.join(polygons)})"

    except Exception as e:
        print(f"[!] Failed geometry extraction for {space.GlobalId}: {e}")
        return None


def get_ifc_project_global_id(model) -> str | None:
    projects = model.by_type("IfcProject")
    if not projects:
        return None
    return getattr(projects[0], "GlobalId", None)


def get_ifc_space_storey_name(space) -> str | None:
    try:
        for rel in getattr(space, "Decomposes", []) or []:
            parent = getattr(rel, "RelatingObject", None)
            if parent and parent.is_a("IfcBuildingStorey"):
                return parent.Name
    except Exception:
        pass
    return None



def get_zone_space_guids(model, zone) -> set[str]:
    """Returns GlobalIds of IfcSpace objects assigned to an IfcZone."""
    space_guids: set[str] = set()

    try:
        for rel in getattr(zone, "IsGroupedBy", []) or []:
            if not rel or not rel.is_a("IfcRelAssignsToGroup"):
                continue
            for obj in getattr(rel, "RelatedObjects", []) or []:
                if obj and obj.is_a("IfcSpace"):
                    space_guids.add(obj.GlobalId)
    except Exception:
        pass

    # Fallback for IFC files / IfcOpenShell versions where inverse attributes
    # are unavailable or incomplete.
    if not space_guids:
        try:
            for rel in model.by_type("IfcRelAssignsToGroup"):
                relating_group = getattr(rel, "RelatingGroup", None)
                if relating_group and relating_group.id() == zone.id():
                    for obj in getattr(rel, "RelatedObjects", []) or []:
                        if obj and obj.is_a("IfcSpace"):
                            space_guids.add(obj.GlobalId)
        except Exception:
            pass

    return space_guids


def build_zone_space_map(model, spaces: list) -> tuple[list[dict], set[str]]:
    """
    Builds deterministic IfcZone -> IfcSpace records.

    One zone becomes one BA unit. A zone may contain one or many spaces. The
    returned set is used to identify spaces that are not assigned to any zone.
    """
    spaces_by_guid = {space.GlobalId: space for space in spaces}
    space_order = {space.GlobalId: index for index, space in enumerate(spaces)}
    zone_records: list[dict] = []
    all_zoned_space_guids: set[str] = set()

    for index, zone in enumerate(model.by_type("IfcZone"), start=1):
        related_guids = get_zone_space_guids(model, zone)
        related_spaces = [spaces_by_guid[guid] for guid in related_guids if guid in spaces_by_guid]
        related_spaces.sort(key=lambda space: space_order.get(space.GlobalId, 10**9))
        all_zoned_space_guids.update(space.GlobalId for space in related_spaces)

        zone_records.append({
            "index": index,
            "zone": zone,
            "guid": zone.GlobalId,
            "name": getattr(zone, "Name", None),
            "long_name": getattr(zone, "LongName", None),
            "spaces": related_spaces,
            "space_guids": [space.GlobalId for space in related_spaces],
            "space_count": len(related_spaces),
        })

    return zone_records, all_zoned_space_guids


# ------------------------------------------------------------
# Public working-table population
# ------------------------------------------------------------
def insert_public_ifc_space(cursor, table_name: str, guid: str, name: str | None, long_name: str | None,
                            clean_psets: dict, wkt_geom: str | None, srid: int):
    if wkt_geom:
        query = sql.SQL(
            """
            INSERT INTO public.{table_name}
                (global_id, name, long_name, properties, geom)
            VALUES
                (%s, %s, %s, %s, ST_GeomFromText(%s, %s))
            ON CONFLICT (global_id) DO UPDATE
            SET
                name = EXCLUDED.name,
                long_name = EXCLUDED.long_name,
                properties = EXCLUDED.properties,
                geom = EXCLUDED.geom;
            """
        ).format(table_name=sql.Identifier(table_name))
        cursor.execute(query, (guid, name, long_name, Json(clean_psets), wkt_geom, srid))
    else:
        query = sql.SQL(
            """
            INSERT INTO public.{table_name}
                (global_id, name, long_name, properties)
            VALUES
                (%s, %s, %s, %s)
            ON CONFLICT (global_id) DO UPDATE
            SET
                name = EXCLUDED.name,
                long_name = EXCLUDED.long_name,
                properties = EXCLUDED.properties;
            """
        ).format(table_name=sql.Identifier(table_name))
        cursor.execute(query, (guid, name, long_name, Json(clean_psets)))


# ------------------------------------------------------------
# LADM population
# ------------------------------------------------------------
def insert_ifc_model(cursor, ifc_path: Path, model) -> str:
    """Populates qld_ladm.ifc_model and returns ifc_model_id."""
    file_hash = sha256_file(ifc_path)
    ifc_schema = getattr(model, "schema", None)
    project_global_id = get_ifc_project_global_id(model)

    cursor.execute(
        """
        INSERT INTO qld_ladm.ifc_model
            (filename, file_sha256, ifc_schema, project_global_id, source_path, description)
        VALUES
            (%s, %s, %s, %s, %s, %s)
        ON CONFLICT (file_sha256) DO UPDATE
        SET
            filename = EXCLUDED.filename,
            ifc_schema = EXCLUDED.ifc_schema,
            project_global_id = EXCLUDED.project_global_id,
            source_path = EXCLUDED.source_path,
            description = EXCLUDED.description
        RETURNING ifc_model_id;
        """,
        (
            ifc_path.name,
            file_hash,
            str(ifc_schema) if ifc_schema else None,
            project_global_id,
            str(ifc_path),
            "Imported by IFC-to-Queensland-LADM Streamlit workflow."
        )
    )
    return cursor.fetchone()[0]


def upsert_ladm_spatial_unit(cursor, space, wkt_geom: str | None, srid: int, lookup_codes: dict, clean_psets: dict) -> str:
    """
    Inserts/updates qld_ladm.qld_la_spatial_unit for one IfcSpace.
    Refinements:
      - area_m2 is calculated from ST_Area(geom)
      - parcel_subtype_code comes from lookup_parcel_subtype, default 'property'
      - description stores the IFC property sets as JSON text
    """
    guid = space.GlobalId
    name = space.Name
    long_name = getattr(space, "LongName", None)
    suid = f"IFCSPACE:{guid}"
    label = name or long_name or guid
    description_json = psets_to_description(clean_psets)

    cursor.execute(
        """
        SELECT spatial_unit_id
        FROM qld_ladm.qld_la_spatial_unit
        WHERE suid = %s
          AND end_lifespan_version IS NULL
        ORDER BY begin_lifespan_version DESC
        LIMIT 1;
        """,
        (suid,)
    )
    row = cursor.fetchone()

    if row:
        spatial_unit_id = row[0]
        if wkt_geom:
            cursor.execute(
                """
                WITH g AS (
                    SELECT ST_GeomFromText(%s, %s) AS geom
                )
                UPDATE qld_ladm.qld_la_spatial_unit AS su
                SET
                    label = %s,
                    dimension_type_code = %s,
                    surface_relation_type_code = %s,
                    parcel_subtype_code = %s,
                    geom = g.geom,
                    area_m2 = ST_Area(g.geom),
                    reference_point = ST_PointOnSurface(ST_Envelope(ST_Force2D(g.geom))),
                    description = %s
                FROM g
                WHERE su.spatial_unit_id = %s
                RETURNING su.spatial_unit_id;
                """,
                (
                    wkt_geom,
                    srid,
                    label,
                    lookup_codes["dimension_type_code"],
                    lookup_codes["surface_relation_type_code"],
                    lookup_codes["parcel_subtype_code"],
                    description_json,
                    spatial_unit_id,
                )
            )
        else:
            cursor.execute(
                """
                UPDATE qld_ladm.qld_la_spatial_unit
                SET
                    label = %s,
                    dimension_type_code = %s,
                    surface_relation_type_code = %s,
                    parcel_subtype_code = %s,
                    geom = NULL,
                    area_m2 = NULL,
                    reference_point = NULL,
                    description = %s
                WHERE spatial_unit_id = %s
                RETURNING spatial_unit_id;
                """,
                (
                    label,
                    lookup_codes["dimension_type_code"],
                    lookup_codes["surface_relation_type_code"],
                    lookup_codes["parcel_subtype_code"],
                    description_json,
                    spatial_unit_id,
                )
            )
        return cursor.fetchone()[0]

    if wkt_geom:
        cursor.execute(
            """
            WITH g AS (
                SELECT ST_GeomFromText(%s, %s) AS geom
            )
            INSERT INTO qld_ladm.qld_la_spatial_unit
                (suid, label, dimension_type_code, surface_relation_type_code,
                 parcel_subtype_code, geom, area_m2, reference_point, description)
            SELECT
                %s, %s, %s, %s,
                %s, g.geom, ST_Area(g.geom), ST_PointOnSurface(ST_Envelope(ST_Force2D(g.geom))), %s
            FROM g
            RETURNING spatial_unit_id;
            """,
            (
                wkt_geom,
                srid,
                suid,
                label,
                lookup_codes["dimension_type_code"],
                lookup_codes["surface_relation_type_code"],
                lookup_codes["parcel_subtype_code"],
                description_json,
            )
        )
    else:
        cursor.execute(
            """
            INSERT INTO qld_ladm.qld_la_spatial_unit
                (suid, label, dimension_type_code, surface_relation_type_code,
                 parcel_subtype_code, geom, area_m2, reference_point, description)
            VALUES
                (%s, %s, %s, %s, %s, NULL, NULL, NULL, %s)
            RETURNING spatial_unit_id;
            """,
            (
                suid,
                label,
                lookup_codes["dimension_type_code"],
                lookup_codes["surface_relation_type_code"],
                lookup_codes["parcel_subtype_code"],
                description_json,
            )
        )

    return cursor.fetchone()[0]



def upsert_ladm_ba_unit_from_zone(
    cursor,
    zone_record: dict,
    ba_unit_type_code: str,
    ifc_model_id: str | None = None,
) -> str:
    """Inserts or updates one active qld_la_ba_unit for one IfcZone."""
    zone = zone_record["zone"]
    index = zone_record["index"]
    guid = zone_record["guid"]
    name = zone_record.get("name")
    long_name = zone_record.get("long_name")

    uid = f"IFCZONE:{guid}"
    ba_name = name or long_name or f"IFC zone {index}"
    zone_psets = clean_psets_for_json(ifcopenshell.util.element.get_psets(zone))
    description = json.dumps({
        "source": "IfcZone",
        "ifc_model_id": str(ifc_model_id) if ifc_model_id else None,
        "global_id": guid,
        "zone_index": index,
        "zone_name": name,
        "zone_long_name": long_name,
        "space_count": zone_record.get("space_count", len(zone_record.get("spaces", []))),
        "space_global_ids": zone_record.get("space_guids", []),
        "ba_unit_type_code": ba_unit_type_code,
        "mapping_status": "candidate",
        "property_sets": zone_psets,
        "note": (
            "BA unit generated from an IFC IfcZone. Ownership and legal status "
            "remain provisional until validated against authoritative records."
        ),
    }, ensure_ascii=False, sort_keys=True)

    cursor.execute(
        """
        SELECT ba_unit_id
        FROM qld_ladm.qld_la_ba_unit
        WHERE uid = %s
          AND end_lifespan_version IS NULL
        ORDER BY begin_lifespan_version DESC
        LIMIT 1;
        """,
        (uid,),
    )
    row = cursor.fetchone()

    if row:
        ba_unit_id = row[0]
        cursor.execute(
            """
            UPDATE qld_ladm.qld_la_ba_unit
            SET
                name = %s,
                ba_unit_type_code = %s,
                surveyed = false,
                description = %s
            WHERE ba_unit_id = %s
            RETURNING ba_unit_id;
            """,
            (ba_name, ba_unit_type_code, description, ba_unit_id),
        )
        return cursor.fetchone()[0]

    cursor.execute(
        """
        INSERT INTO qld_ladm.qld_la_ba_unit
            (uid, name, ba_unit_type_code, surveyed, description)
        VALUES
            (%s, %s, %s, false, %s)
        RETURNING ba_unit_id;
        """,
        (uid, ba_name, ba_unit_type_code, description),
    )
    return cursor.fetchone()[0]


def upsert_fallback_ba_unit(cursor, ba_unit_type_code: str, model_scope: str) -> str:
    """
    Creates a model-scoped fallback BA unit for unzoned spaces.

    This is deliberately optional because grouping unzoned spaces into a legal
    unit is an assumption that should normally be resolved in the source IFC.
    """
    uid = f"IFC:FALLBACK:{model_scope}"
    ba_name = "Unzoned IFC spaces"
    description = json.dumps({
        "source": "fallback",
        "model_scope": model_scope,
        "mapping_status": "candidate",
        "note": (
            "Fallback BA unit for IfcSpace records not assigned to an IfcZone. "
            "This grouping is non-authoritative and should be validated."
        ),
    }, ensure_ascii=False, sort_keys=True)

    cursor.execute(
        """
        SELECT ba_unit_id
        FROM qld_ladm.qld_la_ba_unit
        WHERE uid = %s
          AND end_lifespan_version IS NULL
        ORDER BY begin_lifespan_version DESC
        LIMIT 1;
        """,
        (uid,),
    )
    row = cursor.fetchone()

    if row:
        ba_unit_id = row[0]
        cursor.execute(
            """
            UPDATE qld_ladm.qld_la_ba_unit
            SET name = %s, ba_unit_type_code = %s, surveyed = false, description = %s
            WHERE ba_unit_id = %s
            RETURNING ba_unit_id;
            """,
            (ba_name, ba_unit_type_code, description, ba_unit_id),
        )
        return cursor.fetchone()[0]

    cursor.execute(
        """
        INSERT INTO qld_ladm.qld_la_ba_unit
            (uid, name, ba_unit_type_code, surveyed, description)
        VALUES
            (%s, %s, %s, false, %s)
        RETURNING ba_unit_id;
        """,
        (uid, ba_name, ba_unit_type_code, description),
    )
    return cursor.fetchone()[0]


def sync_ba_unit_spatial_units(cursor, ba_unit_id: str, spatial_unit_ids: list[str]) -> dict:
    """Makes the BAUnit-SpatialUnit junction exactly match the current IFC zone."""
    desired = set(spatial_unit_ids)

    cursor.execute(
        """
        SELECT spatial_unit_id
        FROM qld_ladm.junc_ba_unit_spatial_unit
        WHERE ba_unit_id = %s;
        """,
        (ba_unit_id,),
    )
    existing = {row[0] for row in cursor.fetchall()}

    to_remove = existing - desired
    to_add = desired - existing

    for spatial_unit_id in to_remove:
        cursor.execute(
            """
            DELETE FROM qld_ladm.junc_ba_unit_spatial_unit
            WHERE ba_unit_id = %s AND spatial_unit_id = %s;
            """,
            (ba_unit_id, spatial_unit_id),
        )

    for spatial_unit_id in to_add:
        cursor.execute(
            """
            INSERT INTO qld_ladm.junc_ba_unit_spatial_unit
                (ba_unit_id, spatial_unit_id)
            VALUES
                (%s, %s)
            ON CONFLICT (ba_unit_id, spatial_unit_id) DO NOTHING;
            """,
            (ba_unit_id, spatial_unit_id),
        )

    return {
        "linked": len(desired),
        "added": len(to_add),
        "removed": len(to_remove),
    }


def refresh_ba_unit_measurements(cursor, ba_unit_id: str) -> None:
    """Aggregates recorded measurements from the BA unit's linked spatial units."""
    cursor.execute(
        """
        WITH totals AS (
            SELECT
                SUM(su.area_m2) AS area_m2,
                SUM(su.volume_m3) AS volume_m3
            FROM qld_ladm.junc_ba_unit_spatial_unit AS j
            JOIN qld_ladm.qld_la_spatial_unit AS su
              ON su.spatial_unit_id = j.spatial_unit_id
            WHERE j.ba_unit_id = %s
              AND su.end_lifespan_version IS NULL
        )
        UPDATE qld_ladm.qld_la_ba_unit AS ba
        SET
            area_m2 = totals.area_m2,
            volume_m3 = totals.volume_m3
        FROM totals
        WHERE ba.ba_unit_id = %s;
        """,
        (ba_unit_id, ba_unit_id),
    )


def get_ba_unit_identity(cursor, ba_unit_id: str) -> tuple[str, str | None]:
    cursor.execute(
        """
        SELECT uid, name
        FROM qld_ladm.qld_la_ba_unit
        WHERE ba_unit_id = %s;
        """,
        (ba_unit_id,),
    )
    row = cursor.fetchone()
    if not row:
        raise ValueError(f"Could not find BA unit for ba_unit_id={ba_unit_id}")
    return row[0], row[1]


def upsert_placeholder_owner_party(
    cursor,
    ba_unit_uid: str,
    ba_unit_name: str | None,
    owner_index: int,
    lookup_codes: dict,
) -> tuple[str, str]:
    """Creates a stable, BA-unit-specific provisional owner party."""
    party_pid = f"IFCOWNER:{ba_unit_uid}:{owner_index}"
    display_name = ba_unit_name or ba_unit_uid
    party_name = f"Unspecified owner {owner_index} of {display_name}"
    description = json.dumps({
        "source": "IFC-to-LADM importer",
        "mapping_status": "candidate",
        "ba_unit_uid": ba_unit_uid,
        "owner_index": owner_index,
        "note": (
            "Placeholder owner created because the IFC zone does not provide "
            "authoritative ownership-party information."
        ),
    }, ensure_ascii=False, sort_keys=True)

    cursor.execute(
        """
        SELECT party_id
        FROM qld_ladm.qld_la_party
        WHERE pid = %s
          AND end_lifespan_version IS NULL
        ORDER BY begin_lifespan_version DESC
        LIMIT 1;
        """,
        (party_pid,),
    )
    row = cursor.fetchone()

    if row:
        party_id = row[0]
        cursor.execute(
            """
            UPDATE qld_ladm.qld_la_party
            SET name = %s, party_type_code = %s, description = %s
            WHERE party_id = %s
            RETURNING party_id;
            """,
            (party_name, lookup_codes["party_type_code"], description, party_id),
        )
        party_id = cursor.fetchone()[0]
    else:
        cursor.execute(
            """
            INSERT INTO qld_ladm.qld_la_party
                (pid, name, party_type_code, description)
            VALUES
                (%s, %s, %s, %s)
            RETURNING party_id;
            """,
            (party_pid, party_name, lookup_codes["party_type_code"], description),
        )
        party_id = cursor.fetchone()[0]

    cursor.execute(
        """
        INSERT INTO qld_ladm.junc_party_party_role
            (party_id, party_role_type_code)
        VALUES
            (%s, %s)
        ON CONFLICT (party_id, party_role_type_code) DO NOTHING;
        """,
        (party_id, lookup_codes["party_role_type_code"]),
    )

    return party_id, party_pid


def upsert_ownership_right(
    cursor,
    ba_unit_id: str,
    ba_unit_uid: str,
    party_id: str,
    party_pid: str,
    owner_index: int,
    owner_count: int,
    lookup_codes: dict,
) -> str:
    """Creates or updates an ownership qld_la_rrr parent and right subtype row."""
    if owner_count < 1:
        raise ValueError("owner_count must be at least 1")

    rid = f"IFCOWNERSHIP:{ba_unit_uid}:{owner_index}"
    share_numerator = 1
    share_denominator = int(owner_count)
    description = json.dumps({
        "source": "IFC-to-LADM importer",
        "mapping_status": "candidate",
        "ba_unit_uid": ba_unit_uid,
        "party_pid": party_pid,
        "right_type": lookup_codes["right_type_code"],
        "share": f"{share_numerator}/{share_denominator}",
        "note": (
            "Provisional ownership right created to satisfy the LADM association. "
            "Replace or validate it using authoritative title/registry data."
        ),
    }, ensure_ascii=False, sort_keys=True)

    cursor.execute(
        """
        SELECT rrr_id, rrr_kind
        FROM qld_ladm.qld_la_rrr
        WHERE rid = %s
          AND end_lifespan_version IS NULL
        ORDER BY begin_lifespan_version DESC
        LIMIT 1;
        """,
        (rid,),
    )
    row = cursor.fetchone()

    if row:
        rrr_id, rrr_kind = row
        if rrr_kind != "right":
            raise ValueError(f"Existing RRR {rid} has rrr_kind={rrr_kind}; expected right.")

        cursor.execute(
            """
            UPDATE qld_ladm.qld_la_rrr
            SET
                ba_unit_id = %s,
                party_id = %s,
                description = %s,
                share_check = true,
                share_numerator = %s,
                share_denominator = %s
            WHERE rrr_id = %s
            RETURNING rrr_id;
            """,
            (
                ba_unit_id,
                party_id,
                description,
                share_numerator,
                share_denominator,
                rrr_id,
            ),
        )
        rrr_id = cursor.fetchone()[0]
    else:
        cursor.execute(
            """
            INSERT INTO qld_ladm.qld_la_rrr
                (rid, ba_unit_id, party_id, rrr_kind, description,
                 share_check, share_numerator, share_denominator)
            VALUES
                (%s, %s, %s, 'right', %s, true, %s, %s)
            RETURNING rrr_id;
            """,
            (
                rid,
                ba_unit_id,
                party_id,
                description,
                share_numerator,
                share_denominator,
            ),
        )
        rrr_id = cursor.fetchone()[0]

    cursor.execute(
        """
        INSERT INTO qld_ladm.qld_la_rrr_right
            (rrr_id, right_type_code, notes)
        VALUES
            (%s, %s, %s)
        ON CONFLICT (rrr_id) DO UPDATE
        SET
            right_type_code = EXCLUDED.right_type_code,
            notes = EXCLUDED.notes;
        """,
        (
            rrr_id,
            lookup_codes["right_type_code"],
            "Provisional ownership subtype generated from an IFC zone.",
        ),
    )

    return rrr_id


def remove_legacy_party_ba_unit_links(cursor, ba_unit_id: str) -> int:
    """
    Removes links created by the old importer.

    junc_party_ba_unit implements baunitAsParty and is not the ownership
    relationship. Ownership is represented by qld_la_rrr.party_id.
    """
    cursor.execute(
        """
        DELETE FROM qld_ladm.junc_party_ba_unit AS j
        USING qld_ladm.qld_la_party AS p
        WHERE j.party_id = p.party_id
          AND j.ba_unit_id = %s
          AND p.pid ~ '^owner[0-9]+$'
          AND j.relationship_note = 'Dummy owner linked to IFC-derived BA unit.';
        """,
        (ba_unit_id,),
    )
    return cursor.rowcount


def sync_placeholder_ownerships(
    cursor,
    ba_unit_id: str,
    placeholder_owner_count: int,
    lookup_codes: dict,
) -> dict:
    """
    Ensures that an IFC-derived BA unit has at least one ownership RRR.

    If authoritative ownership already exists, importer-managed placeholders are
    removed and no new placeholder is created. Otherwise, BA-unit-specific
    provisional parties and rights are synchronised, with shares summing to 1.
    """
    owner_count = int(placeholder_owner_count)
    if owner_count < 1:
        raise ValueError("Every imported BA unit requires at least one ownership RRR.")

    ba_unit_uid, ba_unit_name = get_ba_unit_identity(cursor, ba_unit_id)
    new_prefix = f"IFCOWNERSHIP:{ba_unit_uid}:"
    legacy_prefix = f"OWNERSHIP:{ba_unit_uid}:owner"

    def is_importer_managed(rid: str, description: str | None) -> bool:
        return (
            rid.startswith(new_prefix)
            or (
                rid.startswith(legacy_prefix)
                and "Dummy ownership right generated from IFC" in (description or "")
            )
        )

    # Respect authoritative ownership that may have been added after an earlier
    # IFC import. The importer must not create duplicate legal ownership rights.
    cursor.execute(
        """
        SELECT r.rrr_id, r.rid, r.description
        FROM qld_ladm.qld_la_rrr AS r
        JOIN qld_ladm.qld_la_rrr_right AS rr
          ON rr.rrr_id = r.rrr_id
        WHERE r.ba_unit_id = %s
          AND r.rrr_kind = 'right'
          AND rr.right_type_code = %s
          AND r.end_lifespan_version IS NULL;
        """,
        (ba_unit_id, lookup_codes["right_type_code"]),
    )
    existing_ownerships = cursor.fetchall()
    authoritative_ownerships = [
        row for row in existing_ownerships
        if not is_importer_managed(row[1], row[2])
    ]

    if authoritative_ownerships:
        managed_rrr_ids = [
            rrr_id for rrr_id, rid, description in existing_ownerships
            if is_importer_managed(rid, description)
        ]
        for managed_rrr_id in managed_rrr_ids:
            cursor.execute(
                "DELETE FROM qld_ladm.qld_la_rrr WHERE rrr_id = %s;",
                (managed_rrr_id,),
            )

        removed_legacy_links = remove_legacy_party_ba_unit_links(cursor, ba_unit_id)
        return {
            "parties": 0,
            "rights": len(authoritative_ownerships),
            "stale_rights_removed": len(managed_rrr_ids),
            "legacy_party_ba_unit_links_removed": removed_legacy_links,
            "used_authoritative_ownership": True,
        }

    desired_rids: set[str] = set()
    party_ids: list[str] = []
    rrr_ids: list[str] = []

    for owner_index in range(1, owner_count + 1):
        party_id, party_pid = upsert_placeholder_owner_party(
            cursor=cursor,
            ba_unit_uid=ba_unit_uid,
            ba_unit_name=ba_unit_name,
            owner_index=owner_index,
            lookup_codes=lookup_codes,
        )
        rrr_id = upsert_ownership_right(
            cursor=cursor,
            ba_unit_id=ba_unit_id,
            ba_unit_uid=ba_unit_uid,
            party_id=party_id,
            party_pid=party_pid,
            owner_index=owner_index,
            owner_count=owner_count,
            lookup_codes=lookup_codes,
        )
        desired_rids.add(f"IFCOWNERSHIP:{ba_unit_uid}:{owner_index}")
        party_ids.append(party_id)
        rrr_ids.append(rrr_id)

    # Synchronise only rows clearly managed by this importer. This also removes
    # legacy OWNERSHIP:...:ownerN rows generated by the previous code version.
    cursor.execute(
        """
        SELECT rrr_id, rid, description
        FROM qld_ladm.qld_la_rrr
        WHERE ba_unit_id = %s
          AND end_lifespan_version IS NULL;
        """,
        (ba_unit_id,),
    )
    stale_rrr_ids: list[str] = []

    for existing_rrr_id, existing_rid, existing_description in cursor.fetchall():
        if (
            is_importer_managed(existing_rid, existing_description)
            and existing_rid not in desired_rids
        ):
            stale_rrr_ids.append(existing_rrr_id)

    for stale_rrr_id in stale_rrr_ids:
        cursor.execute(
            "DELETE FROM qld_ladm.qld_la_rrr WHERE rrr_id = %s;",
            (stale_rrr_id,),
        )

    removed_legacy_links = remove_legacy_party_ba_unit_links(cursor, ba_unit_id)

    return {
        "parties": len(party_ids),
        "rights": len(rrr_ids),
        "stale_rights_removed": len(stale_rrr_ids),
        "legacy_party_ba_unit_links_removed": removed_legacy_links,
        "used_authoritative_ownership": False,
    }


def assert_ba_unit_has_ownership_right(cursor, ba_unit_id: str) -> None:
    """Fails the zone transaction if the BA unit has no active ownership right."""
    cursor.execute(
        """
        SELECT EXISTS (
            SELECT 1
            FROM qld_ladm.qld_la_rrr AS r
            JOIN qld_ladm.qld_la_rrr_right AS rr
              ON rr.rrr_id = r.rrr_id
            WHERE r.ba_unit_id = %s
              AND r.rrr_kind = 'right'
              AND rr.right_type_code = 'Ownership'
              AND r.end_lifespan_version IS NULL
        );
        """,
        (ba_unit_id,),
    )
    if not cursor.fetchone()[0]:
        raise ValueError(f"BA unit {ba_unit_id} has no active ownership right.")


def insert_ifc_space_mapping(cursor, ifc_model_id: str, guid: str, spatial_unit_id: str,
                             name: str | None, long_name: str | None, storey_name: str | None):
    """Populates qld_ladm.ifc_space_mapping to preserve IFC→LADM traceability."""
    cursor.execute(
        """
        INSERT INTO qld_ladm.ifc_space_mapping
            (ifc_model_id, ifc_space_global_id, spatial_unit_id,
             mapping_status, mapping_confidence, mapping_method,
             source_space_name, source_space_long_name, source_storey_name, notes)
        VALUES
            (%s, %s, %s, 'candidate', 1.0, 'IfcSpace.GlobalId',
             %s, %s, %s, %s)
        ON CONFLICT (ifc_model_id, ifc_space_global_id, spatial_unit_id) DO UPDATE
        SET
            mapping_status = EXCLUDED.mapping_status,
            mapping_confidence = EXCLUDED.mapping_confidence,
            mapping_method = EXCLUDED.mapping_method,
            source_space_name = EXCLUDED.source_space_name,
            source_space_long_name = EXCLUDED.source_space_long_name,
            source_storey_name = EXCLUDED.source_storey_name,
            notes = EXCLUDED.notes;
        """,
        (
            ifc_model_id,
            guid,
            spatial_unit_id,
            name,
            long_name,
            storey_name,
            "Automatic candidate mapping from IFC IfcSpace.GlobalId to qld_la_spatial_unit.suid."
        )
    )


def insert_ifc_space_properties(cursor, ifc_model_id: str, guid: str, psets: dict) -> int:
    """Flattens IfcSpace property sets into qld_ladm.ifc_space_property."""
    inserted_or_updated = 0
    clean_psets = clean_psets_for_json(psets)

    for pset_name, props in clean_psets.items():
        if not isinstance(props, dict):
            continue

        for prop_name, prop_value in props.items():
            if isinstance(prop_value, (dict, list)):
                prop_value = json.dumps(prop_value, ensure_ascii=False, sort_keys=True)
            elif prop_value is not None:
                prop_value = str(prop_value)

            cursor.execute(
                """
                INSERT INTO qld_ladm.ifc_space_property
                    (ifc_model_id, ifc_space_global_id, property_set_name, property_name, property_value)
                VALUES
                    (%s, %s, %s, %s, %s)
                ON CONFLICT (ifc_model_id, ifc_space_global_id, property_set_name, property_name) DO UPDATE
                SET
                    property_value = EXCLUDED.property_value;
                """,
                (ifc_model_id, guid, pset_name, prop_name, prop_value)
            )
            inserted_or_updated += 1

    return inserted_or_updated


# ------------------------------------------------------------
# Main IFC import workflow
# ------------------------------------------------------------

def import_ifc_spaces_to_postgis_and_ladm(
    ifc_path: Path,
    table_name: str,
    srid: int,
    populate_ladm: bool = True,
    create_fallback_ba_unit: bool = False,
    placeholder_owner_count: int = 1,
):
    """
    Extracts IfcSpace geometry and populates the Queensland LADM schema.

    Mapping rules:
      * IfcSpace -> qld_la_spatial_unit
      * IfcZone -> qld_la_ba_unit
      * IfcRelAssignsToGroup -> junc_ba_unit_spatial_unit
      * Each imported BA unit -> at least one provisional Ownership RRR

    IFC does not normally contain authoritative title ownership. The generated
    ownership party/right is therefore explicitly marked as a candidate and
    must be replaced or validated using registry data.
    """
    if int(placeholder_owner_count) < 1:
        raise ValueError("placeholder_owner_count must be at least 1")

    model = ifcopenshell.open(str(ifc_path))
    spaces = model.by_type("IfcSpace")
    zones = model.by_type("IfcZone")

    geom_settings = ifcopenshell.geom.settings()
    geom_settings.set(geom_settings.USE_WORLD_COORDS, True)

    conn = connect_db()
    cursor = conn.cursor()

    try:
        # Required by schema trigger functions that use unqualified table names.
        cursor.execute("SET search_path TO qld_ladm, public;")
        setup_database(cursor, table_name, srid)

        ifc_model_id = None
        lookup_codes = None

        if populate_ladm:
            lookup_codes = ensure_static_ladm_lookup_values(cursor)
            ifc_model_id = insert_ifc_model(cursor, ifc_path, model)

        inserted = 0
        with_geom = 0
        without_geom = 0
        space_errors: list[str] = []
        zone_errors: list[str] = []

        ladm_spatial_units = 0
        ladm_ba_units = 0
        ladm_junctions = 0
        ladm_rights = 0
        ladm_parties = 0
        junction_links_added = 0
        junction_links_removed = 0
        stale_rights_removed = 0
        legacy_party_ba_unit_links_removed = 0
        ifc_mappings = 0
        ifc_properties = 0

        spatial_unit_ids_by_space_guid: dict[str, str] = {}

        for space in spaces:
            guid = space.GlobalId
            name = space.Name
            long_name = getattr(space, "LongName", None)
            storey_name = get_ifc_space_storey_name(space)

            psets = ifcopenshell.util.element.get_psets(space)
            clean_psets = clean_psets_for_json(psets)
            wkt_geom = extract_geometry_wkt(space, geom_settings)

            try:
                cursor.execute("SAVEPOINT one_space")

                insert_public_ifc_space(
                    cursor=cursor,
                    table_name=table_name,
                    guid=guid,
                    name=name,
                    long_name=long_name,
                    clean_psets=clean_psets,
                    wkt_geom=wkt_geom,
                    srid=srid,
                )

                if wkt_geom:
                    with_geom += 1
                else:
                    without_geom += 1

                if populate_ladm:
                    spatial_unit_id = upsert_ladm_spatial_unit(
                        cursor=cursor,
                        space=space,
                        wkt_geom=wkt_geom,
                        srid=srid,
                        lookup_codes=lookup_codes,
                        clean_psets=clean_psets,
                    )
                    spatial_unit_ids_by_space_guid[guid] = spatial_unit_id
                    ladm_spatial_units += 1

                    insert_ifc_space_mapping(
                        cursor=cursor,
                        ifc_model_id=ifc_model_id,
                        guid=guid,
                        spatial_unit_id=spatial_unit_id,
                        name=name,
                        long_name=long_name,
                        storey_name=storey_name,
                    )
                    ifc_mappings += 1
                    ifc_properties += insert_ifc_space_properties(cursor, ifc_model_id, guid, psets)

                cursor.execute("RELEASE SAVEPOINT one_space")
                inserted += 1

            except Exception as exc:
                cursor.execute("ROLLBACK TO SAVEPOINT one_space")
                cursor.execute("RELEASE SAVEPOINT one_space")
                message = f"IfcSpace {guid}: {exc}"
                space_errors.append(message)
                print(f"[!] Insert failed for {message}")

        zone_records: list[dict] = []
        all_zoned_space_guids: set[str] = set()
        empty_zone_guids: list[str] = []

        if populate_ladm:
            zone_records, all_zoned_space_guids = build_zone_space_map(model, spaces)

            for zone_record in zone_records:
                zone_guid = zone_record["guid"]
                related_spaces = zone_record["spaces"]

                # A BA unit generated from a zone should have at least one spatial unit.
                if not related_spaces:
                    empty_zone_guids.append(zone_guid)
                    print(f"[!] Skipped empty IfcZone {zone_guid} ({zone_record.get('name')!r}).")
                    continue

                try:
                    cursor.execute("SAVEPOINT one_zone")

                    desired_spatial_unit_ids = [
                        spatial_unit_ids_by_space_guid[space.GlobalId]
                        for space in related_spaces
                        if space.GlobalId in spatial_unit_ids_by_space_guid
                    ]
                    if not desired_spatial_unit_ids:
                        raise ValueError("None of the zone's spaces were successfully mapped to spatial units.")

                    ba_type_code = ba_unit_type_code_for_zone(cursor, zone_record, is_fallback=False)
                    ba_unit_id = upsert_ladm_ba_unit_from_zone(
                        cursor=cursor,
                        zone_record=zone_record,
                        ba_unit_type_code=ba_type_code,
                        ifc_model_id=ifc_model_id,
                    )

                    link_stats = sync_ba_unit_spatial_units(
                        cursor=cursor,
                        ba_unit_id=ba_unit_id,
                        spatial_unit_ids=desired_spatial_unit_ids,
                    )
                    refresh_ba_unit_measurements(cursor, ba_unit_id)

                    ownership_stats = sync_placeholder_ownerships(
                        cursor=cursor,
                        ba_unit_id=ba_unit_id,
                        placeholder_owner_count=int(placeholder_owner_count),
                        lookup_codes=lookup_codes,
                    )
                    assert_ba_unit_has_ownership_right(cursor, ba_unit_id)

                    ladm_ba_units += 1
                    ladm_junctions += link_stats["linked"]
                    junction_links_added += link_stats["added"]
                    junction_links_removed += link_stats["removed"]
                    ladm_parties += ownership_stats["parties"]
                    ladm_rights += ownership_stats["rights"]
                    stale_rights_removed += ownership_stats["stale_rights_removed"]
                    legacy_party_ba_unit_links_removed += ownership_stats[
                        "legacy_party_ba_unit_links_removed"
                    ]

                    cursor.execute("RELEASE SAVEPOINT one_zone")

                except Exception as exc:
                    cursor.execute("ROLLBACK TO SAVEPOINT one_zone")
                    cursor.execute("RELEASE SAVEPOINT one_zone")
                    message = f"IfcZone {zone_guid}: {exc}"
                    zone_errors.append(message)
                    print(f"[!] Insert failed for {message}")

            unzoned_spaces = [
                space for space in spaces
                if space.GlobalId not in all_zoned_space_guids
            ]

            if create_fallback_ba_unit and unzoned_spaces:
                try:
                    cursor.execute("SAVEPOINT fallback_ba")

                    desired_spatial_unit_ids = [
                        spatial_unit_ids_by_space_guid[space.GlobalId]
                        for space in unzoned_spaces
                        if space.GlobalId in spatial_unit_ids_by_space_guid
                    ]
                    if not desired_spatial_unit_ids:
                        raise ValueError("No unzoned space was successfully mapped to a spatial unit.")

                    project_global_id = get_ifc_project_global_id(model)
                    model_scope = project_global_id or str(ifc_model_id)
                    fallback_record = {
                        "name": "Unzoned IFC spaces",
                        "long_name": None,
                    }
                    fallback_type_code = ba_unit_type_code_for_zone(
                        cursor,
                        fallback_record,
                        is_fallback=True,
                    )
                    fallback_ba_unit_id = upsert_fallback_ba_unit(
                        cursor,
                        fallback_type_code,
                        model_scope=model_scope,
                    )

                    link_stats = sync_ba_unit_spatial_units(
                        cursor,
                        fallback_ba_unit_id,
                        desired_spatial_unit_ids,
                    )
                    refresh_ba_unit_measurements(cursor, fallback_ba_unit_id)
                    ownership_stats = sync_placeholder_ownerships(
                        cursor,
                        fallback_ba_unit_id,
                        placeholder_owner_count=int(placeholder_owner_count),
                        lookup_codes=lookup_codes,
                    )
                    assert_ba_unit_has_ownership_right(cursor, fallback_ba_unit_id)

                    ladm_ba_units += 1
                    ladm_junctions += link_stats["linked"]
                    junction_links_added += link_stats["added"]
                    junction_links_removed += link_stats["removed"]
                    ladm_parties += ownership_stats["parties"]
                    ladm_rights += ownership_stats["rights"]
                    stale_rights_removed += ownership_stats["stale_rights_removed"]
                    legacy_party_ba_unit_links_removed += ownership_stats[
                        "legacy_party_ba_unit_links_removed"
                    ]

                    cursor.execute("RELEASE SAVEPOINT fallback_ba")

                except Exception as exc:
                    cursor.execute("ROLLBACK TO SAVEPOINT fallback_ba")
                    cursor.execute("RELEASE SAVEPOINT fallback_ba")
                    message = f"Fallback BA unit: {exc}"
                    zone_errors.append(message)
                    print(f"[!] Insert failed for {message}")

        conn.commit()

        unzoned_space_guids = (
            [space.GlobalId for space in spaces if space.GlobalId not in all_zoned_space_guids]
            if populate_ladm
            else []
        )

        return {
            "ifc_model_id": str(ifc_model_id) if ifc_model_id else None,
            "spaces_found": len(spaces),
            "zones_found": len(zones),
            "zones_with_spaces": len(zone_records) - len(empty_zone_guids),
            "empty_zone_guids": empty_zone_guids,
            "unzoned_space_guids": unzoned_space_guids,
            "inserted": inserted,
            "with_geom": with_geom,
            "without_geom": without_geom,
            "ladm_spatial_units": ladm_spatial_units,
            "ladm_ba_units": ladm_ba_units,
            "ladm_junctions": ladm_junctions,
            "junction_links_added": junction_links_added,
            "junction_links_removed": junction_links_removed,
            "ladm_parties": ladm_parties,
            "ladm_rights": ladm_rights,
            "stale_rights_removed": stale_rights_removed,
            "legacy_party_ba_unit_links_removed": legacy_party_ba_unit_links_removed,
            "ifc_mappings": ifc_mappings,
            "ifc_properties": ifc_properties,
            "space_errors": space_errors,
            "zone_errors": zone_errors,
        }

    except Exception:
        conn.rollback()
        raise
    finally:
        cursor.close()
        conn.close()


# ------------------------------------------------------------
# 3D Tiles and Cesium helpers
# ------------------------------------------------------------
def create_pg2b3dm_ready_table(source_table: str, target_table: str, srid: int):
    """
    Converts PolyhedralSurfaceZ geometries into a MultiPolygonZ table.
    This helps when pg2b3dm has trouble reading PolyhedralSurfaceZ directly.
    """
    conn = connect_db()
    cursor = conn.cursor()

    try:
        cursor.execute("CREATE EXTENSION IF NOT EXISTS postgis_sfcgal;")
        conn.commit()
    except Exception:
        conn.rollback()
        pass

    idx_name = f"idx_{target_table[:45]}_centroid"

    cursor.execute(
        sql.SQL(
            """
            DROP TABLE IF EXISTS public.{target_table};

            CREATE TABLE public.{target_table} AS
            SELECT
                s.global_id,
                s.name,
                s.long_name,
                ST_Multi(
                    ST_CollectionExtract(
                        ST_Collect(d.geom),
                        3
                    )
                )::GEOMETRY(MultiPolygonZ, {srid}) AS geom
            FROM public.{source_table} AS s
            CROSS JOIN LATERAL ST_Dump(CG_Tesselate(s.geom)) AS d
            WHERE s.geom IS NOT NULL
            GROUP BY
                s.global_id,
                s.name,
                s.long_name;

            CREATE INDEX {idx_name}
            ON public.{target_table}
            USING gist(ST_Centroid(ST_Envelope(geom)));

            ANALYZE public.{target_table};
            """
        ).format(
            source_table=sql.Identifier(source_table),
            target_table=sql.Identifier(target_table),
            idx_name=sql.Identifier(idx_name),
            srid=sql.Literal(int(srid))
        )
    )

    conn.commit()
    cursor.close()
    conn.close()


def run_pg2b3dm(table_name: str, output_dir: Path):
    """Runs pg2b3dm and writes 3D Tiles to output_dir."""
    if output_dir.exists():
        shutil.rmtree(output_dir)

    output_dir.mkdir(parents=True, exist_ok=True)

    connection_string = (
        f"Host={DB_CONFIG['host']};"
        f"Port={DB_CONFIG['port']};"
        f"Username={DB_CONFIG['user']};"
        f"Password={DB_CONFIG['password']};"
        f"Database={DB_CONFIG['dbname']};"
        f"CommandTimeOut=0"
    )

    cmd = [
        os.environ.get("PG2B3DM_EXECUTABLE", "pg2b3dm.exe" if os.name == "nt" else "pg2b3dm"),
        "--connection", connection_string,
        "-c", "geom",
        "-t", f"public.{table_name}",
        "-a", "global_id,name,long_name",
        "-o", str(output_dir)
    ]

    result = subprocess.run(
        cmd,
        capture_output=True,
        text=True,
        shell=False
    )

    if result.returncode != 0:
        raise RuntimeError(
            "pg2b3dm failed.\n\n"
            f"STDOUT:\n{result.stdout}\n\n"
            f"STDERR:\n{result.stderr}"
        )

    return result.stdout


def find_tileset_json(output_dir: Path) -> Path:
    """Finds tileset.json created by pg2b3dm."""
    matches = list(output_dir.rglob("tileset.json"))

    if not matches:
        raise FileNotFoundError(
            f"No tileset.json was found under {output_dir}"
        )

    return matches[0]


def write_cesium_index_html(tileset_folder: Path):
    """Creates a simple CesiumJS viewer next to tileset.json."""
    html = """
<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="utf-8">
    <title>IFC 3D Tiles Viewer</title>

    <script src="https://cesium.com/downloads/cesiumjs/releases/1.132/Build/Cesium/Cesium.js"></script>
    <link href="https://cesium.com/downloads/cesiumjs/releases/1.132/Build/Cesium/Widgets/widgets.css" rel="stylesheet">

    <style>
        html, body, #cesiumContainer {
            width: 100%;
            height: 100%;
            margin: 0;
            padding: 0;
            overflow: hidden;
        }

        #errorBox {
            position: absolute;
            top: 10px;
            left: 10px;
            z-index: 999;
            max-width: 600px;
            padding: 12px;
            background: rgba(255, 255, 255, 0.95);
            color: #b00020;
            font-family: monospace;
            display: none;
            white-space: pre-wrap;
        }
    </style>
</head>

<body>
    <div id="cesiumContainer"></div>
    <div id="errorBox"></div>

    <script>
        const viewer = new Cesium.Viewer("cesiumContainer", {
            animation: false,
            timeline: false,
            geocoder: false,
            baseLayerPicker: true,
            sceneModePicker: true,
            homeButton: true,
            navigationHelpButton: false,
            selectionIndicator: true,
            infoBox: true
        });

        async function loadTileset() {
            try {
                const tileset = await Cesium.Cesium3DTileset.fromUrl("./tileset.json");
                viewer.scene.primitives.add(tileset);
                await viewer.zoomTo(tileset);
            } catch (error) {
                console.error(error);
                const errorBox = document.getElementById("errorBox");
                errorBox.style.display = "block";
                errorBox.textContent = "Could not load tileset.json:\\n\\n" + error;
            }
        }

        loadTileset();
    </script>
</body>
</html>
"""

    index_path = tileset_folder / "index.html"
    index_path.write_text(html, encoding="utf-8")
    return index_path


@st.cache_resource
def start_static_server(root_folder: str, port: int):
    """Starts a simple HTTP server to serve Cesium output files."""
    handler = partial(SimpleHTTPRequestHandler, directory=root_folder)
    server = ThreadingHTTPServer(("localhost", port), handler)

    thread = threading.Thread(
        target=server.serve_forever,
        daemon=True
    )
    thread.start()

    return server


# ------------------------------------------------------------
# Read-only SQL query workspace helpers
# ------------------------------------------------------------
def _first_sql_keyword(query: str) -> str:
    """Returns the first SQL keyword after leading whitespace and comments."""
    cleaned = re.sub(r"^\s*(?:--[^\n]*(?:\n|$)|/\*.*?\*/\s*)*", "", query, flags=re.DOTALL)
    match = re.match(r"([A-Za-z]+)", cleaned)
    return match.group(1).upper() if match else ""


def _normalise_query_value(value):
    """Makes database values easier to display in a Streamlit dataframe and CSV."""
    if isinstance(value, memoryview):
        return value.tobytes().hex()
    if isinstance(value, bytes):
        return value.hex()
    if isinstance(value, (dict, list, tuple)):
        return json.dumps(value, ensure_ascii=False, default=str)
    return value


def _unique_column_names(description) -> list[str]:
    """Creates unique dataframe column names when a query returns duplicate aliases."""
    names = []
    used = {}
    for column in description:
        base = column.name
        used[base] = used.get(base, 0) + 1
        names.append(base if used[base] == 1 else f"{base}_{used[base]}")
    return names


def execute_readonly_query(query: str) -> dict:
    """
    Executes one database query inside a PostgreSQL read-only transaction.

    The transaction-level protection prevents INSERT, UPDATE, DELETE, DDL, and
    other persistent database changes even if a user attempts them indirectly.
    """
    query = query.strip()
    if not query:
        raise ValueError("Please enter a SQL query.")

    allowed_first_keywords = {"SELECT", "WITH", "EXPLAIN", "VALUES", "TABLE", "SHOW"}
    first_keyword = _first_sql_keyword(query)
    if first_keyword not in allowed_first_keywords:
        raise ValueError(
            "Only read-only queries are allowed. Start the query with SELECT, WITH, "
            "EXPLAIN, VALUES, TABLE, or SHOW."
        )

    conn = connect_db()
    cursor = None
    started = time.perf_counter()

    try:
        conn.set_session(readonly=True, autocommit=False)
        cursor = conn.cursor()

        # Keep schema references convenient and stop unexpectedly expensive queries.
        cursor.execute("SET LOCAL search_path TO qld_ladm, public;")
        cursor.execute(
            "SELECT set_config('statement_timeout', %s, true);",
            (f"{int(60) * 1000}ms",)
        )

        cursor.execute(query)

        if cursor.description is None:
            columns = []
            rows = []
            truncated = False
        else:
            columns = _unique_column_names(cursor.description)
            fetched = cursor.fetchmany(int(1000) + 1)
            truncated = len(fetched) > int(1000)
            fetched = fetched[:int(1000)]
            rows = [
                [_normalise_query_value(value) for value in row]
                for row in fetched
            ]

        elapsed = time.perf_counter() - started
        conn.rollback()

        return {
            "columns": columns,
            "rows": rows,
            "truncated": truncated,
            "elapsed_seconds": elapsed,
        }

    except Exception:
        conn.rollback()
        raise
    finally:
        if cursor is not None:
            cursor.close()
        conn.close()


# ------------------------------------------------------------
# Main UI
# ------------------------------------------------------------
if "show_sql_workspace" not in st.session_state:
    st.session_state.show_sql_workspace = False


def toggle_sql_workspace():
    """Shows or hides the read-only SQL workspace."""
    st.session_state.show_sql_workspace = not st.session_state.show_sql_workspace

DEFAULT_SQL_QUERY = """SELECT 
    t.label as legal_sapce, 
    s.name as legal_zone, 
    t.area_m2 as space_area, 
    s.area_m2 as zone_area, 
    ST_AsEWKT(t.geom) AS geometry, 
    t.description 
from 
    qld_ladm.qld_la_spatial_unit t 
    left join qld_ladm.junc_ba_unit_spatial_unit r
        on t.spatial_unit_id = r.spatial_unit_id 
    left join qld_ladm.qld_la_ba_unit s
        on r.ba_unit_id = s.ba_unit_id 
order by 
    s.name desc"""


def reset_sql_editor():
    """Restores the default SQL query and clears previous results."""
    st.session_state.sql_editor_text = DEFAULT_SQL_QUERY
    st.session_state.pop("sql_query_result", None)
    st.session_state.pop("sql_query_error", None)

conversion_column, sql_column = st.columns(2, gap="large")

# ------------------------------------------------------------
# Part 1: IFC conversion and visualisation
# ------------------------------------------------------------
with conversion_column:
    with st.container(key="conversion_card"):
        st.markdown("### IFC Conversion and 3D Visualisation")

        # st.markdown(
        #     """
        #     <div class="prototype-subtitle">
        #         Transform IFC data into LADM-linked 3D Tiles
        #         and explore the result through an interactive Cesium viewer.
        #     </div>
        #     """,
        #     unsafe_allow_html=True
        # )

        uploaded_ifc = st.file_uploader(
            "Upload an IFC file",
            type=["ifc"],
            accept_multiple_files=False,
            key="ifc_file_upload"
        )

        run_button = st.button(
            "Convert and Visualise IFC",
            type="primary",
            width="stretch",
            key="convert_ifc_button"
        )


# ------------------------------------------------------------
# Part 2: SQL workspace
# ------------------------------------------------------------
with sql_column:
    with st.container(key="sql_card"):
        st.markdown("### SQL Data Exploration")

        st.markdown(
            """
            <div class="prototype-subtitle">
                Query and inspect cadastral data
                through a secure read-only SQL workspace.
            </div>
            """,
            unsafe_allow_html=True
        )

        sql_button_text = (
            "Hide SQL Workspace"
            if st.session_state.show_sql_workspace
            else "Open SQL Workspace"
        )

        st.button(
            sql_button_text,
            type="secondary",
            width="stretch",
            key="open_sql_button",
            on_click=toggle_sql_workspace
        )


if uploaded_ifc and run_button:
    OUTPUT_ROOT.mkdir(parents=True, exist_ok=True)

    job_id = uuid.uuid4().hex[:8]
    job_dir = OUTPUT_ROOT / f"job_{job_id}"
    job_dir.mkdir(parents=True, exist_ok=True)

    ifc_path = job_dir / uploaded_ifc.name
    ifc_path.write_bytes(uploaded_ifc.getbuffer())

    source_table = safe_table_name(uploaded_ifc.name, prefix="ifc_spaces")
    b3dm_table = safe_table_name(uploaded_ifc.name, prefix="ifc_spaces_b3dm")

    tiles_output_dir = job_dir / "tiles"

    try:
        with st.status("Processing IFC file...", expanded=True) as status:

            stats = import_ifc_spaces_to_postgis_and_ladm(
                ifc_path=ifc_path,
                table_name=source_table,
                srid=int(SRID),
                populate_ladm=True,
                # Do not invent a legal BA unit for unzoned spaces. Fix the
                # zone assignment in Revit/IFC, or deliberately set this to True.
                create_fallback_ba_unit=False,
                # IFC has no authoritative owner data, so create one provisional
                # full-share ownership RRR per imported BA unit.
                placeholder_owner_count=1,
            )

            st.write(f"Legal spaces found: `{stats['spaces_found']}`")
            st.write(f"Legal zones found: `{stats['zones_found']}`")
            st.write(f"BA units populated: `{stats['ladm_ba_units']}`")
            st.write(f"Ownership rights ensured: `{stats['ladm_rights']}`")

            if stats["unzoned_space_guids"]:
                st.warning(
                    "Unzoned IfcSpace objects were not assigned to a BA unit: "
                    + ", ".join(stats["unzoned_space_guids"])
                )

            if stats["zone_errors"]:
                st.warning("Some IfcZone records could not be populated. See the application log.")


            conversion_table_for_pg2b3dm = source_table

            # st.write("Running pg2b3dm...")
            pg2b3dm_output = run_pg2b3dm(
                table_name=conversion_table_for_pg2b3dm,
                output_dir=tiles_output_dir
            )

            # st.write("Finding tileset.json...")
            tileset_path = find_tileset_json(tiles_output_dir)
            # st.write(f"Found tileset: `{tileset_path}`")

            # st.write("Creating CesiumJS index.html...")
            index_path = write_cesium_index_html(tileset_path.parent)
            # st.write(f"Viewer file: `{index_path}`")

            # st.write("Starting local static server...")
            start_static_server(str(OUTPUT_ROOT), int(9000))

            relative_index_path = index_path.relative_to(OUTPUT_ROOT).as_posix()
            viewer_url = f"http://localhost:{int(9000)}/{relative_index_path}"

            status.update(
                label="Done. LADM population and CesiumJS viewer are ready.",
                state="complete"
            )

        st.success("QLD LADM database population completed successfully.")
        # st.markdown(f"**Cesium viewer URL:** {viewer_url}")

        components.iframe(
            viewer_url,
            height=750,
            scrolling=False
        )

        # with st.expander("pg2b3dm output"):
        #     st.code(pg2b3dm_output)

    except Exception as e:
        st.error("The conversion failed.")
        st.exception(e)

elif run_button and not uploaded_ifc:
    st.warning("Please upload an IFC file first.")

# ------------------------------------------------------------
# SQL query workspace UI
# ------------------------------------------------------------
if st.session_state.show_sql_workspace:
    st.divider()
    st.header("SQL Data Exploration")

    if "sql_editor_text" not in st.session_state:
        st.session_state.sql_editor_text = DEFAULT_SQL_QUERY


    with st.container(key="sql_editor_panel"):
        st.markdown(
            """
            <div class="sql-editor-title">
                PostgreSQL / PostGIS Query Editor
            </div>

            <div class="sql-editor-description">
                Write a read-only SQL query to explore the Queensland LADM database.
                Supported commands include SELECT, WITH, EXPLAIN, VALUES, TABLE, and SHOW.
            </div>
            """,
            unsafe_allow_html=True
        )

        query_text = st.text_area(
            "SQL query",
            key="sql_editor_text",
            height=300,
            label_visibility="collapsed",
            placeholder="Enter a read-only PostgreSQL/PostGIS query...",
            help=(
                "Queries run in a read-only transaction. "
                "Use a LIMIT clause when exploring large database tables."
            )
        )

        reset_column, tip_column = st.columns([1, 4])

        with reset_column:
            st.button(
                "Reset query",
                key="reset_sql_query",
                type="secondary",
                width="stretch",
                on_click=reset_sql_editor
            )

        with tip_column:
            st.caption(
                " "
            )

    run_query_col, clear_result_col = st.columns([1, 5])
    with run_query_col:
        execute_query_button = st.button("▶ Run query", type="primary", key="execute_sql_query")
    with clear_result_col:
        clear_query_result_button = st.button("Clear result", key="clear_sql_query_result")

    if clear_query_result_button:
        st.session_state.pop("sql_query_result", None)
        st.session_state.pop("sql_query_error", None)

    if execute_query_button:
        st.session_state.pop("sql_query_error", None)
        try:
            with st.spinner("Running SQL query..."):
                st.session_state.sql_query_result = execute_readonly_query(
                    query=query_text
                    # max_rows=int(sql_max_rows),
                    # timeout_seconds=int(sql_timeout_seconds)
                )
        except Exception as exc:
            st.session_state.pop("sql_query_result", None)
            st.session_state.sql_query_error = str(exc)

    if st.session_state.get("sql_query_error"):
        st.error("The SQL query could not be completed.")
        st.code(st.session_state.sql_query_error)

    query_result = st.session_state.get("sql_query_result")
    if query_result is not None:
        result_df = pd.DataFrame(query_result["rows"], columns=query_result["columns"])

        metric_col1, metric_col2, metric_col3 = st.columns(3)
        metric_col1.metric("Rows displayed", len(result_df))

        if query_result["truncated"]:
            st.warning(
                f"More than {int(1000):,} rows were returned. "
                "Only the first rows up to the configured display limit are shown."
            )

        if result_df.empty and not query_result["columns"]:
            st.info("The query completed successfully but did not return a result set.")
        else:
            st.dataframe(result_df, use_container_width=True, hide_index=True)
            st.download_button(
                "⬇ Download result as CSV",
                data=result_df.to_csv(index=False).encode("utf-8"),
                file_name="sql_query_result.csv",
                mime="text/csv",
                key="download_sql_result"
            )

    with st.expander("Example queries", expanded=False):
        st.code(
            """-- List tables in the Queensland LADM schema
    SELECT table_name
    FROM information_schema.tables
    WHERE table_schema = 'qld_ladm'
    ORDER BY table_name;

    -- Count core LADM records
    SELECT
        (SELECT COUNT(*) FROM qld_ladm.qld_la_spatial_unit) AS spatial_units,
        (SELECT COUNT(*) FROM qld_ladm.qld_la_ba_unit) AS ba_units,
        (SELECT COUNT(*) FROM qld_ladm.qld_la_party) AS parties,
        (SELECT COUNT(*) FROM qld_ladm.qld_la_rrr) AS rrrs;

    -- Show BA units and their linked spatial units
    SELECT
        bu.uid AS ba_unit_uid,
        bu.name AS ba_unit_name,
        su.suid AS spatial_unit_uid,
        su.label AS spatial_unit_label
    FROM qld_ladm.qld_la_ba_unit AS bu
    JOIN qld_ladm.junc_ba_unit_spatial_unit AS j
      ON j.ba_unit_id = bu.ba_unit_id
    JOIN qld_ladm.qld_la_spatial_unit AS su
      ON su.spatial_unit_id = j.spatial_unit_id
    ORDER BY bu.name, su.label;""",
            language="sql"
        )
