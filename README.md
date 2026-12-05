# Retail & Inventory Management System

A database course project: a complete SQL Server database (design, DDL, DML, security, queries) and a desktop dashboard application (Python, Tkinter) that reads and writes the same database. Everything that happens in the store (sales, returns, purchases, stock changes, edits made by managers) is recorded in the database and shows up on the dashboard seconds later.

---

## Contents

1. [Features](#1-features)
2. [Technology](#2-technology)
3. [Project files](#3-project-files)
4. [Database design](#4-database-design)
5. [Normalization](#5-normalization)
6. [How the database keeps itself correct](#6-how-the-database-keeps-itself-correct)
7. [Security (DCL)](#7-security-dcl)
8. [SQL queries](#8-sql-queries)
9. [The desktop application](#9-the-desktop-application)
10. [Setup and run](#10-setup-and-run)
11. [Demo accounts](#11-demo-accounts)
12. [Troubleshooting](#12-troubleshooting)
13. [Scope and limitations](#13-scope-and-limitations)

---

## 1. Features

- **Sales (point of sale):** cart, optional customer, one-click checkout. A sale lowers stock automatically and can never push stock below zero.
- **Returns and cancellations:** a returned or cancelled sale puts the goods back through the stock ledger (done with SQL, see the sample data in `Retail_Inventory_DB.sql`; the desktop application covers sales, not returns).
- **Purchasing:** purchase orders to suppliers; receiving an order adds stock (also done with SQL in the sample data).
- **Single warehouse stock** with a reorder level per product and a low-stock report.
- **Stock ledger:** every change of quantity is a row in `Stock_Movements`. Nothing is ever edited or deleted, a mistake is fixed with a reversing movement.
- **Audit log:** every edit of products, employees, suppliers, customers and inventory is stored with the old and new values and who made it.
- **Two roles:** *Staff* run daily operations and can only view master data. *Managers* can also edit products and **the employees who report directly to them** (the `Employees` table has a self-relationship through `Manager_ID`).
- **Live dashboard:** KPIs, monthly sales chart, low-stock list and a feed of recent database changes, refreshed every 5 seconds. When a manager edits something, the change appears in the feed.
- **Light and dark theme** in the desktop application.

## 2. Technology

| Part | Technology |
|---|---|
| Database | Microsoft SQL Server (Express is enough), T-SQL, SSMS |
| Application | Python 3, Tkinter (GUI), `pyodbc` (database access), `pandas` and `numpy` (data), `matplotlib` (chart, optional) |
| Diagrams | draw.io (`.drawio` files) |
| Driver | Microsoft ODBC Driver 17 or 18 for SQL Server |

## 3. Project files

| File | What it is |
|---|---|
| `Retail_Inventory_DB.sql` | The whole database: create database, tables (DDL), indexes, triggers, login function, views, sample data (DML). **Run first.** |
| `Retail_Inventory_DCL.sql` | Security: logins, users, roles, `GRANT`, `DENY`, `REVOKE`, permission review. **Run second.** |
| `Retail_Inventory_Queries.sql` | Example queries: joins, subqueries, aggregation, set operators, DML with joins and subqueries. |
| `retail_app.py` | The desktop application. |
| `Retail_Inventory_ERD_Chen.drawio` | Detailed ERD in Chen notation (entities, attributes, keys, derived attributes, weak entity, relationships). |
| `Retail_Inventory_ERD_v5.drawio` | ERD as tables (crow's-foot style) with `1` / `M` at the ends of every relationship. |
| `Retail_Inventory_UseCase_v4.drawio` | Use case diagram (Staff and Manager). |
| `Retail_Inventory_Normalization.md` | The normalization notes in Arabic (the same content is in section 5 below, in English). |
| `retail_dashboard_demo.html` | A static browser demo of the dashboard with sample data. |

---

## 4. Database design

The database is called `RetailInventoryDB` and has **15 tables**, **15 views**, **10 triggers** and **17 indexes**.

### 4.1 Entity relationship diagram

```mermaid
erDiagram
    Categories ||--o{ Products : "groups"
    Products   ||--|| Inventory : "stock of"
    Employees  ||--o{ Employees : "manages"
    Employees  ||--o{ Sales : "makes"
    Customers  |o--o{ Sales : "buys"
    Sales      ||--|{ Sale_Details : "contains"
    Products   ||--o{ Sale_Details : "sold as"
    Sales      ||--o{ Sales_Returns : "returned by"
    Sales_Returns ||--|{ Sales_Return_Details : "contains"
    Products   ||--o{ Sales_Return_Details : "returned as"
    Suppliers  ||--o{ Purchase_Orders : "receives"
    Employees  ||--o{ Purchase_Orders : "creates"
    Purchase_Orders ||--|{ Purchase_Order_Details : "contains"
    Products   ||--o{ Purchase_Order_Details : "ordered as"
    Products   }o--o{ Suppliers : "Product_Suppliers"
    Products   ||--o{ Stock_Movements : "moves"
    Employees  ||--o{ Audit_Log : "changed by"
```

The two `.drawio` ERD files contain the full detail (every attribute, primary and foreign keys, derived attributes, participation). Open them at <https://app.diagrams.net> or in the draw.io desktop app, and export to PNG or PDF from `File > Export as`.

### 4.2 Tables

| Table | Primary key | Purpose and notable columns |
|---|---|---|
| `Categories` | `Category_ID` | Product groups. `Name` is unique. |
| `Employees` | `Employee_ID` | Staff and managers. `Role` is `Manager` or `Staff`. `Manager_ID` references `Employees` itself (the self-relationship). `Username` and `Email` are unique, `Phone` and `Email` are mandatory. `Password_Hash` and `Password_Salt` store the salted SHA2-256 hash, never the password. |
| `Customers` | `Customer_ID` | Optional customer data (a sale may be to a walk-in customer). |
| `Suppliers` | `Supplier_ID` | Every supplier has a mandatory `Phone` and `Email`. |
| `Products` | `Product_ID` | `Cost_Price`, `Sale_Price`, `Is_Active`, `Category_ID`. Prices cannot be negative. |
| `Product_Suppliers` | (`Product_ID`, `Supplier_ID`) | Many-to-many link: which supplier can supply which product. |
| `Inventory` | `Product_ID` | One row per product (1:1): `Quantity_In_Stock` (never below zero), `Reorder_Level`, `Last_Update`. |
| `Sales` | `Sale_ID` | Invoice header: customer, cashier (employee), date, `Total_Amount`, `Status` (`Completed` / `Cancelled`). |
| `Sale_Details` | (`Sale_ID`, `Product_ID`) | Invoice lines with the price and cost **at the time of the sale**. |
| `Sales_Returns` | `Return_ID` | A return of a sale, with reason and employee. |
| `Sales_Return_Details` | (`Return_ID`, `Product_ID`) | Returned lines, refund price, whether the goods were put back in stock. |
| `Purchase_Orders` | `Order_ID` | Order to a supplier. `Status` is `Pending`, `Received` or `Cancelled`. |
| `Purchase_Order_Details` | (`Order_ID`, `Product_ID`) | Ordered quantity, unit cost, received quantity (never more than ordered). |
| `Stock_Movements` | `Movement_ID` | The stock ledger. `Movement_Type` is `PURCHASE_IN`, `SALE_OUT`, `SALE_CANCEL_IN`, `RETURN_IN` or `ADJUSTMENT`, with a reference to the sale, order or return that caused it. |
| `Audit_Log` | `Audit_ID` | Who changed which row, when, and the old and new values as JSON. |

### 4.3 Relationships

| Relationship | Cardinality |
|---|---|
| Category - Product | 1 : M |
| Product - Inventory | 1 : 1 |
| Employee - Employee (manager) | 1 : M, recursive (a manager has many direct reports, the top manager has none above him) |
| Employee - Sale, Employee - Purchase Order, Employee - Return | 1 : M |
| Customer - Sale | 1 : M, optional on the sale side |
| Sale - Sale Details - Product | M : N resolved by `Sale_Details` |
| Sale - Return, Return - Return Details - Product | 1 : M, M : N resolved by `Sales_Return_Details` |
| Supplier - Purchase Order | 1 : M |
| Purchase Order - Purchase Order Details - Product | M : N resolved by `Purchase_Order_Details` |
| Product - Supplier | M : N resolved by `Product_Suppliers` |
| Product - Stock Movement | 1 : M |

### 4.4 Data types

Columns that hold text typed by people and may contain Arabic (names, addresses, notes) use `NVARCHAR`. Technical columns (usernames, statuses, emails, phones, codes) use `VARCHAR`. Money uses `DECIMAL`, so there are no rounding errors.

### 4.5 Constraints

Primary keys, foreign keys, `UNIQUE` (username, email, product name, supplier name, category name) and `CHECK` constraints (non-negative prices and stock, valid statuses and roles, valid email format, a manager cannot be his own manager, received quantity never above the ordered quantity, valid JSON in the audit log).

### 4.6 Indexes (17)

Indexes on the foreign keys and on columns used by the reports (for example sale date, product, movement date). Without them every join and every report would scan the whole table; with them SQL Server jumps straight to the rows it needs. They do not change any result, only the speed.

### 4.7 Views (15)

Views are the read side of the application. The application never has to know the join logic.

| View | Used for |
|---|---|
| `vw_ProductCatalog`, `vw_CustomerList`, `vw_SupplierList`, `vw_PurchaseOrderSummary` | Lists for the screens (safe for staff). |
| `vw_CurrentStock`, `vw_LowStock` | Stock with cost and value; products at or below their reorder level. |
| `vw_SalesProfit`, `vw_DailySales`, `vw_MonthlySales`, `vw_TopProducts` | Revenue, profit and best sellers. |
| `vw_StockLedger`, `vw_StockReconciliation` | The ledger, and a check that `Inventory` equals the sum of all movements. |
| `vw_TeamOverview` | Employees with their manager and sales (managers only). |
| `vw_DashboardKPIs`, `vw_RecentActivity` | The numbers and the change feed on the dashboard. |

---

## 5. Normalization

The goal is to go from "one sheet with everything" to a design where every fact is stored in exactly one place.

### 5.1 Starting point: unnormalized

A sales invoice as it is written on paper, all in one table:

| Sale_ID | Sale_Date | Cashier | Cashier_Manager | Customer | Customer_Phone | Items (Product, Category, Price, Qty) |
|---|---|---|---|---|---|---|
| 1 | 2026-11-26 | Mona | Layla | Sara | 0120... | Water, Beverages, 7, 3 / Chips, Snacks, 12, 2 / Milk, Dairy, 35, 1 |

Problems: the `Items` cell holds several values; the cashier, the manager and the customer phone are repeated on every invoice; if a product price changes it must be edited everywhere.

### 5.2 First normal form (1NF): one value per cell

Every item gets its own row, so no cell holds a list. The key becomes **(Sale_ID, Product_ID)**.

| Sale_ID | Product_ID | Product | Category | Price | Qty | Sale_Date | Cashier | Cashier_Manager | Customer | Customer_Phone |
|---|---|---|---|---|---|---|---|---|---|---|

### 5.3 Second normal form (2NF): no partial dependency on the key

The key is composite, so any column that depends on only part of it moves to its own table.

| Functional dependency | Moves to |
|---|---|
| Product_ID -> Product, Category, Price | table **Products** |
| Sale_ID -> Sale_Date, Cashier, Customer, Customer_Phone | table **Sales** |
| (Sale_ID, Product_ID) -> Qty | stays in **Sale_Details** |

### 5.4 Third normal form (3NF): no transitive dependency

A non-key column that depends on another non-key column moves out.

| Transitive dependency | Solution |
|---|---|
| Product_ID -> Category_ID -> Category_Name | table **Categories** |
| Sale_ID -> Customer_ID -> Customer_Phone | table **Customers** (`Customer_ID` stays in `Sales`) |
| Sale_ID -> Employee_ID -> Employee_Name | table **Employees** |
| Employee_ID -> Manager_ID -> Manager_Name | the same **Employees** table (self-relationship on `Manager_ID`) |
| Order_ID -> Supplier_ID -> Supplier_Name, Phone | table **Suppliers** |

### 5.5 Many-to-many relationships

An M:N relationship becomes a linking table whose key is made of the two foreign keys.

| Relationship | Linking table | Extra columns |
|---|---|---|
| Sales - Products | `Sale_Details` | Quantity, Unit_Price, Unit_Cost |
| Purchase_Orders - Products | `Purchase_Order_Details` | Quantity, Unit_Cost, Received_Quantity |
| Sales_Returns - Products | `Sales_Return_Details` | Quantity, Refund_Price, Is_Restocked |
| Products - Suppliers | `Product_Suppliers` | none |

### 5.6 Functional dependencies of the final design

| Table | Key | Dependencies |
|---|---|---|
| Categories | Category_ID | Category_ID -> Name |
| Employees | Employee_ID | Employee_ID -> Name, Phone, Email, Role, Manager_ID, Username, Password_Hash, Password_Salt, Is_Active |
| Customers | Customer_ID | Customer_ID -> Name, Phone, Email |
| Suppliers | Supplier_ID | Supplier_ID -> Name, Phone, Email |
| Products | Product_ID | Product_ID -> Name, Category_ID, Cost_Price, Sale_Price, Is_Active |
| Inventory | Product_ID | Product_ID -> Quantity_In_Stock, Reorder_Level, Last_Update |
| Sales | Sale_ID | Sale_ID -> Customer_ID, Employee_ID, Sale_Date, Total_Amount, Status |
| Sale_Details | (Sale_ID, Product_ID) | -> Quantity, Unit_Price, Unit_Cost |
| Sales_Returns | Return_ID | Return_ID -> Sale_ID, Employee_ID, Return_Date, Reason |
| Sales_Return_Details | (Return_ID, Product_ID) | -> Quantity, Refund_Price, Is_Restocked |
| Purchase_Orders | Order_ID | Order_ID -> Supplier_ID, Employee_ID, Order_Date, Status, Received_Date |
| Purchase_Order_Details | (Order_ID, Product_ID) | -> Quantity, Unit_Cost, Received_Quantity |
| Product_Suppliers | (Product_ID, Supplier_ID) | all columns are the key |
| Stock_Movements | Movement_ID | Movement_ID -> Product_ID, Movement_Type, Quantity_Change, Movement_Date, Employee_ID, Sale_ID, Order_ID, Return_ID, Notes |
| Audit_Log | Audit_ID | Audit_ID -> Table_Name, Record_ID, Action, Old_Values, New_Values, Changed_By, Changed_At |

In every table each determinant is a primary key or a candidate key, so the design satisfies **BCNF**. Candidate keys besides the primary keys: `Employees.Username`, `Employees.Email`, `Products.Name`, `Suppliers.Name`, `Categories.Name` (all `UNIQUE`).

### 5.7 Deliberate redundancy (denormalization)

These columns repeat information on purpose, and each one is protected inside the database.

| Column | Why it exists | Protection |
|---|---|---|
| `Sale_Details.Unit_Price`, `Unit_Cost` | The price and cost **at the time of the sale**. It is not the same fact as `Products.Sale_Price`, which changes. Old invoices must stay as they were. | Copied from `Products` when the sale is saved, inside the same transaction. |
| `Sales.Total_Amount` | The sum of the invoice lines, stored for fast reports. | Calculated in the same transaction as the sale. |
| `Inventory.Quantity_In_Stock` | The sum of all stock movements, stored to know the balance without adding the whole ledger. | Updated only by a trigger; direct edits are blocked; `vw_StockReconciliation` checks it against the ledger. |
| `Audit_Log.Old_Values` / `New_Values` (JSON) | A snapshot of the row before and after an edit. It must not change when the source row changes later. | The table is append-only (trigger). |

### 5.8 Why `Inventory` is a separate table from `Products` (1:1)

Quantity could live inside `Products`, but product data (name, prices) changes rarely and by a manager's decision, while quantity changes with every sale. Separating them reduces locking between the two, and it lets every quantity change come only from the trigger.

### 5.9 Result

15 tables, all in 3NF/BCNF. The only redundancy is deliberate and protected by constraints, triggers or transactions.

---

## 6. How the database keeps itself correct

### 6.1 Stock ledger

`Stock_Movements` is append-only. Each row has a signed `Quantity_Change` and a reference to what caused it (a sale, a purchase order or a return). `PURCHASE_IN`, `SALE_CANCEL_IN` and `RETURN_IN` add stock, `SALE_OUT` removes it, and `ADJUSTMENT` is a manual correction. Because `Inventory.Quantity_In_Stock` has `CHECK (>= 0)`, a sale of more than what is in stock is rejected by the database itself.

### 6.2 Transactions

Every business operation is a few plain `INSERT` / `UPDATE` statements inside **one transaction**: it is saved completely or not at all. A sale, for example:

1. `INSERT` the invoice into `Sales`.
2. For each item: `INSERT` into `Sale_Details` (price and cost copied from `Products`) and `INSERT` a `SALE_OUT` row into `Stock_Movements`.
3. `UPDATE` `Sales.Total_Amount`.
4. `COMMIT`. If anything fails (for example not enough stock), everything is rolled back.

### 6.3 Triggers (10)

| Trigger | What it does |
|---|---|
| `trg_Products_CreateInventory` | A new product automatically gets an `Inventory` row with quantity 0. |
| `trg_StockMovements_ApplyToInventory` | Every new ledger row is applied to `Inventory` in the same transaction. |
| `trg_StockMovements_Immutable` | Blocks `UPDATE` and `DELETE` on the ledger. |
| `trg_Inventory_GuardQuantity` | Blocks direct edits of `Quantity_In_Stock`; it can only change through a stock movement. |
| `trg_AuditLog_Immutable` | Blocks `UPDATE` and `DELETE` on the audit log. |
| `trg_Products_Audit`, `trg_Employees_Audit`, `trg_Suppliers_Audit`, `trg_Customers_Audit`, `trg_Inventory_Audit` | Write the old and new values (JSON) of every change to `Audit_Log`. The employee who made the change is read from the session (`SESSION_CONTEXT('Actor_ID')`) set by the application. A change made directly in SSMS is also logged, with the actor left empty. |

---

## 7. Security (DCL)

Three layers protect the system. The script `Retail_Inventory_DCL.sql` creates the second one.

| Layer | How |
|---|---|
| 1. Application login | The employee types a username and password. The function `dbo.fn_Login` compares the salted SHA2-256 hash. The password is never stored or compared in clear text. |
| 2. Database roles | The application connects with a SQL user that matches the employee's role: `app_login` (before login), `app_staff` (role `role_Staff`) or `app_manager` (role `role_Manager`). |
| 3. Application rule | A manager edits only the employees who report directly to him: the `UPDATE` has `WHERE Manager_ID = <his id>`. |

### Permissions

| Principal | Allowed |
|---|---|
| `app_login` | `SELECT` on `fn_Login` only. All tables are denied. |
| `role_Staff` | Read products, inventory, customers, suppliers, sales, returns, purchase orders and the stock ledger (not `Employees`, not `Audit_Log`). `INSERT` sales, sale lines, returns, purchase orders and stock movements, and update only the columns a workflow needs (sale total, order status and received quantity, customer details). |
| `role_Manager` | Everything staff can do, plus: read employees (never the password hash or salt), the cost, profit, ledger and team views, `INSERT` products, categories, suppliers and employees, `UPDATE` product, employee and supplier columns, reorder levels, cancel a sale, `DELETE` categories, customers and supplier links. The role is a member of `role_Staff`. |
| Nobody | `INSERT`, `UPDATE` or `DELETE` on `Audit_Log`; `UPDATE` or `DELETE` on `Stock_Movements` (`DENY`, and the triggers block it as well). |

The script also demonstrates `REVOKE` (a temporary permission taken back) and ends with queries that list every permission and role membership for review.

> The SQL passwords in the script (`ChangeMe#...`) are placeholders. Change them before any real use, and change them in `retail_app.py` as well. SQL logins need the server in **SQL Server and Windows Authentication (mixed) mode**.

---

## 8. SQL queries

`Retail_Inventory_Queries.sql` contains ready-to-run examples, each with a one-line description:

| Section | Topics |
|---|---|
| A. Joins | `INNER`, `LEFT`, anti-join, five-table join, **self join** (employee and manager), many-to-many, `FULL OUTER`, `CROSS` |
| B. Subqueries | scalar, `IN`, `EXISTS`, `NOT EXISTS`, correlated, derived table, `ALL`, subquery in `SELECT` |
| C. Aggregation | `GROUP BY` / `HAVING`, `ROLLUP`, `CASE` |
| D. CTEs (advanced) | simple CTE and recursive CTEs over the manager hierarchy |
| E. Window functions (advanced) | `RANK`, `ROW_NUMBER`, running total, `LAG`, share of total |
| F. Set operators | `UNION`, `INTERSECT`, `EXCEPT` |
| G. DML with joins and subqueries | `UPDATE ... JOIN`, `INSERT ... SELECT`, `DELETE` with subquery (wrapped in a transaction that is rolled back, so the data stays unchanged) |

---

## 9. The desktop application

`retail_app.py` is a Tkinter application with a sidebar and four pages.

| Page | Staff | Manager |
|---|---|---|
| **Dashboard** | KPIs, monthly sales, low stock, recent changes | same |
| **Sales** | Search products, add to cart, choose a customer, complete the sale | same |
| **Products** | View | View and edit name, prices, reorder level, active flag |
| **Team** | not shown | View the whole team; edit only the employees who report directly to you |

How it works:

1. The app first connects as `app_login` and calls `dbo.fn_Login(username, password)`.
2. If a row comes back, it reconnects as `app_staff` or `app_manager` according to the role and sets the acting employee in the session so the audit triggers know who made each change.
3. Pages **read** from views and **write** with plain `INSERT` / `UPDATE` statements inside one transaction (commit, or rollback on any error).
4. The dashboard refreshes every 5 seconds, so a change made in the application, or directly in SSMS, appears in the "Recent changes" feed.
5. Database errors are translated into short messages (for example "Not enough stock for one of the products.").

Both ways stay in sync: the application and SSMS read and write the same tables.

---

## 10. Setup and run

### Requirements

- SQL Server (Express is fine) and SQL Server Management Studio (SSMS)
- Python 3.9 or newer (with Tkinter, included in the standard Windows installer)
- Microsoft ODBC Driver 17 or 18 for SQL Server
- Python packages:

```bash
pip install pyodbc pandas numpy matplotlib
```

### Steps

1. **Enable mixed mode** (once): in SSMS right-click the server > *Properties* > *Security* > choose *SQL Server and Windows Authentication mode* > OK, then restart the SQL Server service (right-click the server > *Restart*).
2. Open `Retail_Inventory_DB.sql` in SSMS and run it (F5). It creates the database, tables, indexes, triggers, the login function, the views and the sample data.
3. Open `Retail_Inventory_DCL.sql` and run it. It creates the SQL logins, roles and permissions.
4. Edit the settings at the top of `retail_app.py`:

```python
SERVER   = r"localhost\SQLEXPRESS"     # exactly the server name you type in SSMS
DATABASE = "RetailInventoryDB"
DRIVER   = "ODBC Driver 17 for SQL Server"    # or "ODBC Driver 18 for SQL Server"
ACCOUNTS = {...}                       # the three SQL users and their passwords from the DCL script
```

5. Run the application:

```bash
python retail_app.py
```

6. (Optional) Run the examples in `Retail_Inventory_Queries.sql` section by section.

### Order of scripts

`Retail_Inventory_DB.sql` -> `Retail_Inventory_DCL.sql` -> `retail_app.py`. The queries file can be run at any time after the first script.

---

## 11. Demo accounts

Sign in with the **Username**, not the full name. The password of all demo employees is `Pass@123`.

| Username | Name | Role | Reports to |
|---|---|---|---|
| `ahmed` | Ahmed Hassan | Manager | (top of the hierarchy) |
| `layla` | Layla Samir | Manager | Ahmed |
| `mona` | Mona Ali | Staff (cashier) | Layla |
| `omar` | Omar Khaled | Staff (warehouse) | Ahmed |

```
Ahmed (Manager)
 |- Layla (Manager)
 |     `- Mona (Staff)
 `- Omar (Staff)
```

Try this to see the live behaviour: sign in as `ahmed`, open *Team*, edit Layla's or Omar's phone number, save, and look at the "Recent changes" feed on the Dashboard. Then sign in as `mona` (Staff): the *Team* page is not there and the product edit panel is not shown.

---

## 12. Troubleshooting

| Message | Cause and fix |
|---|---|
| `Named Pipes Provider: Could not open a connection to SQL Server (2)` | The app cannot find the server. Set `SERVER` in `retail_app.py` to the same name you use in SSMS (for Express: `localhost\SQLEXPRESS`). Make sure the SQL Server service (and SQL Server Browser for named instances) is running and TCP/IP is enabled in *SQL Server Configuration Manager*. |
| `Login failed for user 'app_login' (18456)` | The server is not in mixed mode (see step 1 above), or the DCL script was not run, or the password in `ACCOUNTS` differs from the one in the DCL script. To reset: `ALTER LOGIN app_login WITH PASSWORD = N'ChangeMe#Login1', CHECK_POLICY = OFF;` (same for `app_staff` and `app_manager`). |
| `Invalid username or password.` | Use the `Username` column (`ahmed`), not the name (`Ahmed Hassan`). The password is `Pass@123` with a capital P. To test in SSMS: `SELECT * FROM dbo.fn_Login('ahmed', N'Pass@123');` should return one row. |
| `Data source name not found` | The ODBC driver named in `DRIVER` is not installed. Install the driver or switch between 17 and 18. |
| `Not enough stock for one of the products.` | Expected: the database refused a sale that would make stock negative. |

---

## 13. Scope and limitations

- One warehouse, one currency, no taxes or discounts.
- Authentication is deliberately simple (a salted hash and role-based SQL users). For production, use stronger password policies and Windows authentication.
- The `Retail_Inventory_DCL.sql` passwords and the demo employee password are placeholders for the course demo.
- The "direct reports only" rule and the management hierarchy checks (no loops, new manager must be an active manager) are enforced in the application, not in the database.
