# Queensland IFC-to-LADM Framework

## Files
- `qld_ladm_schema.sql`: PostgreSQL schema-only dump (28 tables, 8 views, 13 triggers, 29 explicit indexes).
- `app_final2.py`: Streamlit prototype, IFC extraction with IfcOpenShell, LADM population, Pg2b3dm conversion and CesiumJS viewer.
- `qld_ifc_ladm_query_suite.sql`: 35 example read-only analytical queries.
- `requirements.txt`: Python dependencies (suggested minimums, not a tested lockfile).

## Setup
1. Install Python 3.10 or newer, PostgreSQL (dump produced with 16.14), PostGIS 3.5+ with SFCGAL support for advanced 3D queries, and Pg2b3dm. Put Pg2b3dm on PATH or set the environment variable `PG2B3DM_EXECUTABLE` to its executable path. The original prototype used Windows.
2. Create a fresh database named `ladm` (or choose another name in the app). From a terminal with PostgreSQL client tools available, run the following as a database administrator, adjusting the username if necessary. Use psql 16.14 or a compatible newer client supporting the dump's `\restrict` command.

```sh
createdb -U postgres ladm
psql -U postgres -d ladm -v ON_ERROR_STOP=1 -c "CREATE EXTENSION IF NOT EXISTS postgis WITH SCHEMA public;"
psql -U postgres -d ladm -v ON_ERROR_STOP=1 -c "CREATE EXTENSION IF NOT EXISTS postgis_sfcgal WITH SCHEMA public;"
psql -U postgres -d ladm -v ON_ERROR_STOP=1 -f qld_ladm_schema.sql
```

The dump does not include case-study records or lookup seed data. The importer creates the lookup codes needed for its workflow. Do not restore over an existing schema without a backup. Use an appropriately authorised local database account with rights to populate the schema and create working tables in public.

3. In the extracted package directory:

```sh
python -m venv .venv
```

Activate the environment (Windows PowerShell: `.\.venv\Scripts\Activate.ps1`; Linux/macOS: `source .venv/bin/activate`), then:

```sh
python -m pip install -r requirements.txt
python -m streamlit run app_final2.py
```

4. In the sidebar, enter database connection details and a writable output directory. The password is blank by default unless PGPASSWORD is set. Set the geometry SRID to match the actual IFC coordinates: EPSG:7856 is the example, not a universal CRS. Assigning an SRID does not georeference or transform local IFC coordinates.
5. Upload an IFC model containing legal IfcSpace and IfcZone entities and select Convert and Visualise IFC. The CesiumJS viewer uses internet-hosted assets and a local HTTP server on port 9000. Run locally for trusted users only; do not expose this research prototype publicly. Pg2b3dm must support the geometry and command-line arguments used by the application. Conversion errors may occur after database import.
6. Open the SQL workspace and paste queries individually (without preceding comments if necessary). Replace example parameters such as LOT309 and GlobalIds with actual model values. Queries 24–26 require the SFCGAL CG_* functions. Use a separate read-only database account for untrusted query users; the prototype is not a hardened security boundary.