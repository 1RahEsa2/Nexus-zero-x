# Nexus Zero X

**Autonomous Financial Recovery Agent**

Nexus Zero X is a financial recovery system designed to detect inconsistent financial transactions, investigate failures between payment and ledger services, propose recovery actions, simulate those actions in an isolated environment, and require human approval before executing recovery.

## 1. Project Overview

The system is designed around the following workflow:

1. **Incident Detection:** Receive an incident notification from a service.
2. **Investigation:** Examine payment and ledger transaction states.
3. **Classification:** Determine the type of inconsistency.
4. **Recovery Planning:** Generate a structured recovery proposal.
5. **Simulation:** Test the proposed recovery in an isolated sandbox database.
6. **Validation:** Verify financial consistency and recovery invariants.
7. **Human Approval:** Send the proposal to an engineer for approval.
8. **Execution:** Execute the approved recovery and record an audit trail.

The AI agent is responsible for investigation and recovery reasoning. It must not execute arbitrary SQL or independently bypass the approval process.

## 2. Architecture

The project uses a modular architecture:

| Component | Responsibility |
|---|---|
| FastAPI | Mock Payment and Ledger services and API endpoints |
| LangGraph | Agent workflow and investigation logic |
| Pydantic | Structured data validation |
| PostgreSQL | Main and sandbox databases |
| SQLAlchemy | Python database toolkit and ORM |
| asyncpg | Asynchronous PostgreSQL driver |
| Docker Compose | Container and network management |
| n8n | Workflow integration and human approval |
| Slack | Engineer notifications and approval interface |

### Database separation

- **Main database:** Stores the application's financial transaction records.
- **Sandbox database:** Used to simulate recovery operations without modifying production records.

The sandbox and main database are intentionally separated to reduce the risk of accidental changes to actual financial data.

### Human approval

Recovery actions must be approved before execution. The approval process should be bound to the relevant incident and recovery plan.

## 3. Technology Stack

- Python 3.13
- FastAPI
- LangGraph
- Pydantic
- SQLAlchemy
- PostgreSQL 16
- asyncpg
- Docker and Docker Compose
- n8n
- Slack API

## 4. Prerequisites

Install the following before running the project:

- Python 3.13
- [uv](https://docs.astral.sh/uv/)
- [Docker Desktop](https://www.docker.com/products/docker-desktop/)
- Git
- An existing n8n instance (required for the planned integration workflow)

Verify your installations:

```powershell
python --version
uv --version
docker --version
docker compose version
```

## 5. Getting Started

### Step 1: Clone the repository

```powershell
git clone <REPOSITORY_URL>
cd nexus-zero-x
```

### Step 2: Create the virtual environment and install dependencies

```powershell
uv sync
```

This creates the project virtual environment and installs the dependencies declared in `pyproject.toml` and `uv.lock`.

### Step 3: Windows SQLAlchemy installation workaround

**Important for Windows users:** Some Windows Application Control policies may block SQLAlchemy's compiled C extension, resulting in an error similar to:

```text
ImportError: DLL load failed while importing _collections_cy:
An Application Control policy has blocked this file.
```

This is a Windows security-policy issue, not a PostgreSQL connection problem.

If you encounter this issue, reinstall SQLAlchemy using its pure-Python implementation:

```powershell
$env:DISABLE_SQLALCHEMY_CEXT = "1"

uv pip install --no-binary-package sqlalchemy --reinstall sqlalchemy==2.1.10
```

Verify the installation:

```powershell
uv run python -c "import sqlalchemy; print(sqlalchemy.__version__)"
```

Expected output:

```text
2.1.10
```

**Note:** Run the workaround after `uv sync` if the compiled extension is installed again. The environment variable must be set during the source installation, not merely before importing SQLAlchemy.

This workaround is specific to the affected Windows environment. Linux-based Docker containers generally do not require it.

### Step 4: Configure environment variables

Create your local `.env` file from the example:

```powershell
Copy-Item .env.example .env
```

Update the values in `.env` to match your local configuration.

Never commit `.env` or expose database passwords, API keys, or Slack tokens.

### Step 5: Validate the Python dependencies

```powershell
uv run python -c "import fastapi, langgraph, sqlalchemy; print('Dependencies installed successfully')"
```

Expected output:

```text
Dependencies installed successfully
```

## 6. Running the Infrastructure

Start the database services:

```powershell
docker compose up -d main_db sandbox_db
```

Check their status:

```powershell
docker compose ps
```

Check the database logs if necessary:

```powershell
docker compose logs main_db
docker compose logs sandbox_db
```

The databases should become healthy before dependent services start.

## 7. Running the Mock Services

Start the Payment and Ledger services:

```powershell
docker compose up -d payment_service ledger_service
```

Check their status:

```powershell
docker compose ps
```

Health endpoints:

- Payment Service: `http://localhost:8001/health`
- Ledger Service: `http://localhost:8002/health`

You can test them in PowerShell:

```powershell
Invoke-RestMethod http://localhost:8001/health
Invoke-RestMethod http://localhost:8002/health
```

Both services should return a healthy status.

## 8. Useful Docker Commands

View running containers:

```powershell
docker compose ps
```

View service logs:

```powershell
docker compose logs -f
```

Stop the project containers:

```powershell
docker compose down
```

Restart the database services:

```powershell
docker compose restart main_db sandbox_db
```

**Warning:** Do not use `docker compose down -v` unless you intentionally want to delete the project's persistent database volumes and their data.

## 9. Project Structure

```text
nexus-zero-x/
│
├── data/
│   ├── raw/
│   └── processed/
│
├── database/
│   └── schema.sql
│
├── infrastructure/
│   └── docker/
│
├── sandbox/
│
├── scripts/
│
├── src/
│   └── nexus_zero_x/
│       ├── agent/
│       │
│       └── services/
│           ├── payment/
│           │   └── app/
│           │       └── main.py
│           │
│           └── ledger/
│               └── app/
│                   └── main.py
│
├── tests/
│
├── .env.example
├── .gitignore
├── docker-compose.yml
├── Dockerfile.agent
├── Dockerfile.mock-service
├── pyproject.toml
├── uv.lock
└── README.md
```

## 10. Current Development Status

The project is being developed incrementally.

| Feature | Status |
|---|---|
| Initial architecture design | Completed |
| Project directory structure | Set up |
| Python dependency configuration | Set up |
| uv environment and lockfile | Generated |
| Docker Compose database configuration | Configured |
| Main and sandbox database separation | Configured |
| Mock Payment service health endpoint | Implemented |
| Mock Ledger service health endpoint | Implemented |
| LangGraph investigation workflow | Pending |
| Transaction inconsistency classification | Pending |
| Recovery plan generation | Pending |
| Sandbox recovery simulation | Pending |
| Recovery validation | Pending |
| Slack approval workflow | Pending |
| Controlled recovery execution | Pending |
| Audit trail | Pending |

## 11. Important Development Principles

1. Never allow the LLM to execute arbitrary SQL.
2. Keep the main and sandbox databases isolated.
3. Use restricted database credentials for application services.
4. Require human approval before executing recovery actions.
5. Revalidate the approved recovery plan before execution.
6. Maintain an audit trail of recovery operations.
7. Never treat a proposed recovery as successful until its invariants have been validated.

---

**Project:** Nexus Zero X  
**Purpose:** Autonomous Financial Recovery  
**Development:** Ongoing

---------------
### Checking Database Tables

To list all tables in the main PostgreSQL database:

1. Open a shell inside the database container:

   ```powershell
   docker compose exec main_db sh
   ```

2. Connect to PostgreSQL:

   ```sh
   psql -U "$POSTGRES_USER" -d "$POSTGRES_DB"
   ```

3. List all tables:

   ```sql
   \dt
   ```

4. Exit PostgreSQL:

   ```sql
   \q
   ```

To check the sandbox database, repeat the same steps using:

```powershell
docker compose exec sandbox_db sh
```

**Expected tables:**
- `accounts`
- `transactions`
- `ledger_entries`
- `audit_logs`
- `recovery_records`

**Note:** `\dt` is a PostgreSQL `psql` meta-command, so execute it inside the interactive PostgreSQL terminal, not directly as SQL.


## Loading PaySim Data into PostgreSQL

The project uses an augmented PaySim dataset stored at:

```text
data/processed/paysim_augmented.csv
```

The dataset contains 500 transactions, including simulated payment failures, pending ledger operations, and uncertain transaction states.

### Prerequisites

Before loading the data:

- Docker Desktop must be running.
- The PostgreSQL containers must be running and healthy.
- The `.env` file must contain the main database credentials.
- The CSV file must exist at the path above.

### 1. Start the Main Database

From the project root:

```powershell
docker compose up -d main_db
```

Check its status:

```powershell
docker compose ps
```

Wait until `main_db` reports `healthy`.

### 2. Load the Dataset

Run the following command:

```powershell
docker compose --profile tools run --rm data_loader
```

This command:

- Builds the loader image if necessary.
- Creates a temporary loader container.
- Connects to PostgreSQL through the internal Docker network.
- Reads the augmented CSV.
- Inserts account records and transactions.
- Removes the temporary container after execution.

The loader connects using the Docker service hostname:

```text
Host: main_db
Port: 5432
```

No PostgreSQL host port needs to be exposed.

### 3. Verify the Imported Data

Open the main database shell:

```powershell
docker compose exec main_db sh
```

Connect to PostgreSQL:

```sh
psql -U "$POSTGRES_USER" -d "$POSTGRES_DB"
```

Check the number of transactions:

```sql
SELECT COUNT(*) FROM transactions;
```

Check the number of accounts:

```sql
SELECT COUNT(*) FROM accounts;
```

Check the distribution of transaction scenarios:

```sql
SELECT simulation_scenario, COUNT(*)
FROM transactions
GROUP BY simulation_scenario
ORDER BY simulation_scenario;
```

Exit PostgreSQL:

```sql
\q
```

Then exit the container shell:

```sh
exit
```

### Expected Initial Results

| Item | Expected count |
|---|---:|
| CSV transactions | 500 |
| Unique accounts | 796 |
| Database transactions | 500 |
| Database accounts | 796 |

### Important Notes

- The loader uses `ON CONFLICT (transaction_id) DO NOTHING` to avoid inserting duplicate transactions when rerun.
- Account balances are initialized to `0` as placeholders. Original PaySim balance snapshots are preserved in the transaction records.
- Ledger entries are not generated during initial data loading.
- The loader runs inside Docker and accesses PostgreSQL through `main_db_net`, which remains isolated using `internal: true`.
- Database credentials are supplied through Docker Compose's `env_file` configuration. The `.env` file itself is not copied into the container.
- Never run `docker compose down -v` when you want to preserve database volumes.





notes you can run this command to generate randomly robust password 
python -c "import secrets, string; print(''.join(secrets.choice(string.ascii_letters + string.digits) for _ in range(32)))"
