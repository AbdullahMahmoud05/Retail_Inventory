/* =====================================================================
   Retail & Inventory Management System  -  DCL (Data Control Language)
   Run AFTER Retail_Inventory_DB.sql.  Needs a sysadmin / db_owner account.

   Security model (3 layers)
     1. APPLICATION login: the employee types username + password, checked by
        the function fn_Login against the salted hash stored in Employees.
     2. DATABASE roles (this script): the application connects with a SQL user
        that matches the employee's role.
            app_login   -> can ONLY call fn_Login (used before the user is known)
            app_staff   -> role_Staff   (read + daily operations: sales, returns, purchases)
            app_manager -> role_Manager (everything staff can do + edit master data)
        Permissions are given on TABLES (and on single COLUMNS where needed).
     3. APPLICATION rule: a manager edits only the employees who report directly
        to him (the application adds  WHERE Manager_ID = <his id>  to the UPDATE).

   Passwords below are placeholders: CHANGE THEM before any real use.
   The SQL logins need the server in "SQL Server and Windows Authentication" (mixed) mode.
   ===================================================================== */

/* =====================================================================
   1. LOGINS (server level)
   ===================================================================== */
USE master;
GO
IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'app_login')
    CREATE LOGIN app_login   WITH PASSWORD = N'ChangeMe#Login1',   CHECK_POLICY = OFF;
IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'app_staff')
    CREATE LOGIN app_staff   WITH PASSWORD = N'ChangeMe#Staff1',   CHECK_POLICY = OFF;
IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'app_manager')
    CREATE LOGIN app_manager WITH PASSWORD = N'ChangeMe#Manager1', CHECK_POLICY = OFF;
GO

/* =====================================================================
   2. USERS AND ROLES (database level)
   ===================================================================== */
USE RetailInventoryDB;
GO
IF USER_ID(N'app_login')   IS NULL CREATE USER app_login   FOR LOGIN app_login;
IF USER_ID(N'app_staff')   IS NULL CREATE USER app_staff   FOR LOGIN app_staff;
IF USER_ID(N'app_manager') IS NULL CREATE USER app_manager FOR LOGIN app_manager;
GO
IF DATABASE_PRINCIPAL_ID(N'role_Staff')   IS NULL CREATE ROLE role_Staff;
IF DATABASE_PRINCIPAL_ID(N'role_Manager') IS NULL CREATE ROLE role_Manager;
GO
-- a manager can do everything a staff member can: role_Manager is a member of role_Staff
ALTER ROLE role_Staff   ADD MEMBER role_Manager;
ALTER ROLE role_Staff   ADD MEMBER app_staff;
ALTER ROLE role_Manager ADD MEMBER app_manager;
GO

/* =====================================================================
   3. GRANT
   ===================================================================== */
-- 3.1 before login: only the login function
GRANT SELECT ON dbo.fn_Login TO app_login;

-- 3.2 staff: read the operational tables
GRANT SELECT ON dbo.Products               TO role_Staff;
GRANT SELECT ON dbo.Inventory              TO role_Staff;
GRANT SELECT ON dbo.Categories             TO role_Staff;
GRANT SELECT ON dbo.Customers              TO role_Staff;
GRANT SELECT ON dbo.Suppliers              TO role_Staff;
GRANT SELECT ON dbo.Product_Suppliers      TO role_Staff;
GRANT SELECT ON dbo.Sales                  TO role_Staff;
GRANT SELECT ON dbo.Sale_Details           TO role_Staff;
GRANT SELECT ON dbo.Sales_Returns          TO role_Staff;
GRANT SELECT ON dbo.Sales_Return_Details   TO role_Staff;
GRANT SELECT ON dbo.Purchase_Orders        TO role_Staff;
GRANT SELECT ON dbo.Purchase_Order_Details TO role_Staff;
GRANT SELECT ON dbo.Stock_Movements        TO role_Staff;
-- Employees and Audit_Log are NOT granted to staff (no password hashes, no log).

-- the dashboard views (they read the tables above and Audit_Log through ownership chaining)
GRANT SELECT ON dbo.vw_ProductCatalog       TO role_Staff;
GRANT SELECT ON dbo.vw_CustomerList         TO role_Staff;
GRANT SELECT ON dbo.vw_SupplierList         TO role_Staff;
GRANT SELECT ON dbo.vw_PurchaseOrderSummary TO role_Staff;
GRANT SELECT ON dbo.vw_LowStock             TO role_Staff;
GRANT SELECT ON dbo.vw_DashboardKPIs        TO role_Staff;
GRANT SELECT ON dbo.vw_DailySales           TO role_Staff;
GRANT SELECT ON dbo.vw_MonthlySales         TO role_Staff;
GRANT SELECT ON dbo.vw_RecentActivity       TO role_Staff;

-- 3.3 staff: day-to-day operations = INSERT new documents, update only the columns a workflow changes
GRANT INSERT ON dbo.Sales                  TO role_Staff;
GRANT INSERT ON dbo.Sale_Details           TO role_Staff;
GRANT INSERT ON dbo.Sales_Returns          TO role_Staff;
GRANT INSERT ON dbo.Sales_Return_Details   TO role_Staff;
GRANT INSERT ON dbo.Purchase_Orders        TO role_Staff;
GRANT INSERT ON dbo.Purchase_Order_Details TO role_Staff;
GRANT INSERT ON dbo.Stock_Movements        TO role_Staff;   -- a trigger applies each movement to Inventory
GRANT INSERT ON dbo.Customers              TO role_Staff;

GRANT UPDATE (Total_Amount)                  ON dbo.Sales                  TO role_Staff;
GRANT UPDATE (Status, Received_Date)         ON dbo.Purchase_Orders        TO role_Staff;
GRANT UPDATE (Received_Quantity)             ON dbo.Purchase_Order_Details TO role_Staff;
GRANT UPDATE (Name, Phone, Email)            ON dbo.Customers              TO role_Staff;

-- 3.4 manager: sensitive views (cost, profit, ledger, team)
GRANT SELECT ON dbo.vw_CurrentStock         TO role_Manager;
GRANT SELECT ON dbo.vw_SalesProfit          TO role_Manager;
GRANT SELECT ON dbo.vw_TopProducts          TO role_Manager;
GRANT SELECT ON dbo.vw_StockLedger          TO role_Manager;
GRANT SELECT ON dbo.vw_StockReconciliation  TO role_Manager;
GRANT SELECT ON dbo.vw_TeamOverview         TO role_Manager;

-- 3.5 manager: may read employees (but never the password hash / salt) ...
GRANT SELECT ON dbo.Employees (Employee_ID, Name, Phone, Email, Role, Manager_ID, Username, Is_Active) TO role_Manager;

-- ... and edit master data
GRANT INSERT ON dbo.Employees        TO role_Manager;
GRANT INSERT ON dbo.Products         TO role_Manager;
GRANT INSERT ON dbo.Categories       TO role_Manager;
GRANT INSERT ON dbo.Suppliers        TO role_Manager;
GRANT INSERT ON dbo.Product_Suppliers TO role_Manager;

GRANT UPDATE (Name, Phone, Email, Role, Manager_ID, Is_Active) ON dbo.Employees TO role_Manager;
GRANT UPDATE (Name, Category_ID, Cost_Price, Sale_Price, Is_Active) ON dbo.Products TO role_Manager;
GRANT UPDATE (Reorder_Level)                 ON dbo.Inventory TO role_Manager;
GRANT UPDATE (Name, Phone, Email)            ON dbo.Suppliers TO role_Manager;
GRANT UPDATE (Name)                          ON dbo.Categories TO role_Manager;
GRANT UPDATE (Status)                        ON dbo.Sales     TO role_Manager;   -- cancel a sale

GRANT DELETE ON dbo.Categories        TO role_Manager;
GRANT DELETE ON dbo.Customers         TO role_Manager;
GRANT DELETE ON dbo.Product_Suppliers TO role_Manager;
GO

/* =====================================================================
   4. DENY  - explicit refusals (a DENY always wins, even over a GRANT given through another role)
      Do not deny here anything a manager needs: managers are members of role_Staff.
   ===================================================================== */
-- nobody writes the audit log directly: triggers write it
DENY INSERT, UPDATE, DELETE ON dbo.Audit_Log TO role_Staff, app_login;

-- the stock ledger can never be changed or deleted by an application user (a trigger also blocks it)
DENY UPDATE, DELETE ON dbo.Stock_Movements TO role_Staff, app_login;

-- before login (app_login) the tables are completely closed
DECLARE @sql NVARCHAR(MAX) = N'';
SELECT @sql += N'DENY SELECT, INSERT, UPDATE, DELETE ON dbo.' + QUOTENAME(name) + N' TO app_login;' + CHAR(10)
  FROM sys.tables;
EXEC sys.sp_executesql @sql;
GO

/* =====================================================================
   5. REVOKE - take back a permission (removes the GRANT or DENY entry; it is not a DENY)
   ===================================================================== */
GRANT  SELECT ON dbo.vw_TopProducts TO role_Staff;      -- temporary access...
REVOKE SELECT ON dbo.vw_TopProducts FROM role_Staff;    -- ...taken back: staff does not see best-sellers / profit
GO

/* =====================================================================
   6. REVIEW PERMISSIONS
   ===================================================================== */
SELECT pr.name AS Principal, pr.type_desc, pe.state_desc AS Permission_State, pe.permission_name,
       OBJECT_NAME(pe.major_id) AS On_Object
  FROM sys.database_permissions AS pe
  JOIN sys.database_principals  AS pr ON pr.principal_id = pe.grantee_principal_id
 WHERE pr.name IN (N'app_login', N'app_staff', N'app_manager', N'role_Staff', N'role_Manager')
   AND pe.class_desc = N'OBJECT_OR_COLUMN'
 ORDER BY pr.name, pe.state_desc, On_Object;

SELECT r.name AS Role_Name, m.name AS Member_Name
  FROM sys.database_role_members AS rm
  JOIN sys.database_principals   AS r ON r.principal_id = rm.role_principal_id
  JOIN sys.database_principals   AS m ON m.principal_id = rm.member_principal_id
 WHERE r.name IN (N'role_Staff', N'role_Manager');
GO

/* ---------------------------------------------------------------------
   Clean-up (only when you want to remove the security objects):
   USE RetailInventoryDB;
     ALTER ROLE role_Staff DROP MEMBER role_Manager; ALTER ROLE role_Staff DROP MEMBER app_staff;
     ALTER ROLE role_Manager DROP MEMBER app_manager;
     DROP USER app_login; DROP USER app_staff; DROP USER app_manager;
     DROP ROLE role_Manager; DROP ROLE role_Staff;
   USE master; DROP LOGIN app_login; DROP LOGIN app_staff; DROP LOGIN app_manager;
   --------------------------------------------------------------------- */
