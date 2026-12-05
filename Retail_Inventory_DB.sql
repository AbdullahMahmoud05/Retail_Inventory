/* =====================================================================
   Retail & Inventory Management System  -  SQL Server script (v3)
   ---------------------------------------------------------------------
   Contents
     1. Create database
     2. DDL  : tables + constraints (15 tables) + password-hash function
     3. Indexes
     4. Triggers (stock ledger -> inventory, audit log, protection rules)
     5. Login function (password check)
     6. Views (reports + dashboard)
     7. DML  : sample data (plain INSERT / UPDATE statements)

   Security (DCL: logins, roles, GRANT / DENY / REVOKE) is in
   Retail_Inventory_DCL.sql  -> run it AFTER this script.
   Reports with JOINs / subqueries / CTE / window functions are in
   Retail_Inventory_Queries.sql.

   WARNING: Part 1 DROPS and recreates RetailInventoryDB. Run on a test server.
   Requires SQL Server 2016 SP1 or newer (CREATE OR ALTER, OPENJSON,
   SESSION_CONTEXT).

   Core design rules
     * Inventory.Quantity_In_Stock is NEVER edited directly. Every stock
       change is a row in Stock_Movements (append-only ledger); a trigger
       applies it to Inventory inside the same transaction.
     * Employees form a hierarchy (Manager_ID -> Employee_ID, self-relationship).
       Only a Manager can edit product data / prices / reorder levels, and
       only for employees who report directly to him. Staff can only view
       and run day-to-day operations (sales, returns, purchase orders).
       The permission part is done by the DCL script (GRANT / DENY on tables)
       and the 'direct reports only' part by the application.
     * Every change to master data is written to Audit_Log by triggers
       (who, when, old values, new values) - the dashboard shows it live.
   ===================================================================== */

/* =====================================================================
   1. CREATE DATABASE
   ===================================================================== */
USE master;
GO
IF DB_ID(N'RetailInventoryDB') IS NOT NULL
BEGIN
    ALTER DATABASE RetailInventoryDB SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE RetailInventoryDB;
END
GO
CREATE DATABASE RetailInventoryDB;
GO
USE RetailInventoryDB;
GO

/* =====================================================================
   2. DDL - TABLES
   ===================================================================== */

-- ---------- Master data ----------
CREATE TABLE dbo.Categories (
    Category_ID INT IDENTITY(1,1) NOT NULL,
    Name        NVARCHAR(100)     NOT NULL,
    CONSTRAINT PK_Categories      PRIMARY KEY (Category_ID),
    CONSTRAINT UQ_Categories_Name UNIQUE (Name)
);

-- Employees: self-relationship  Manager_ID -> Employee_ID  (one manager, many direct reports)
CREATE TABLE dbo.Employees (
    Employee_ID   INT IDENTITY(1,1) NOT NULL,
    Name          NVARCHAR(100)     NOT NULL,
    Phone         VARCHAR(20)       NOT NULL,
    Email         VARCHAR(100)      NOT NULL,
    Role          VARCHAR(30)      NOT NULL CONSTRAINT DF_Employees_Role   DEFAULT 'Staff',
    Manager_ID    INT               NULL,                    -- NULL = top of the hierarchy
    Username      VARCHAR(50)      NOT NULL,
    Password_Hash VARBINARY(32)     NOT NULL,                -- SHA2_256(salt + password), never the password itself
    Password_Salt UNIQUEIDENTIFIER  NOT NULL,
    Is_Active     BIT               NOT NULL CONSTRAINT DF_Employees_Active DEFAULT 1,
    CONSTRAINT PK_Employees          PRIMARY KEY (Employee_ID),
    CONSTRAINT UQ_Employees_Username UNIQUE (Username),
    CONSTRAINT UQ_Employees_Email    UNIQUE (Email),
    CONSTRAINT CK_Employees_Email    CHECK (Email LIKE '%_@_%._%'),
    CONSTRAINT CK_Employees_Phone    CHECK (LEN(LTRIM(RTRIM(Phone))) > 0),
    CONSTRAINT FK_Employees_Manager  FOREIGN KEY (Manager_ID) REFERENCES dbo.Employees (Employee_ID),
    CONSTRAINT CK_Employees_Role     CHECK (Role IN ('Manager', 'Staff')),
    CONSTRAINT CK_Employees_NotSelf  CHECK (Manager_ID IS NULL OR Manager_ID <> Employee_ID)
);

CREATE TABLE dbo.Customers (
    Customer_ID INT IDENTITY(1,1) NOT NULL,
    Name        NVARCHAR(100)     NOT NULL,
    Phone       VARCHAR(20)      NULL,
    Email       VARCHAR(100)     NULL,
    CONSTRAINT PK_Customers       PRIMARY KEY (Customer_ID),
    CONSTRAINT CK_Customers_Email CHECK (Email IS NULL OR Email LIKE '%_@_%._%')
);

CREATE TABLE dbo.Suppliers (
    Supplier_ID INT IDENTITY(1,1) NOT NULL,
    Name        NVARCHAR(150)     NOT NULL,
    Phone       VARCHAR(20)      NOT NULL,
    Email       VARCHAR(100)     NOT NULL,
    CONSTRAINT PK_Suppliers       PRIMARY KEY (Supplier_ID),
    CONSTRAINT UQ_Suppliers_Name  UNIQUE (Name),
    CONSTRAINT CK_Suppliers_Email CHECK (Email LIKE '%_@_%._%'),
    CONSTRAINT CK_Suppliers_Phone CHECK (LEN(LTRIM(RTRIM(Phone))) > 0)
);

CREATE TABLE dbo.Products (
    Product_ID  INT IDENTITY(1,1) NOT NULL,
    Name        NVARCHAR(150)     NOT NULL,
    Category_ID INT               NOT NULL,
    Cost_Price  DECIMAL(10,2)     NOT NULL,
    Sale_Price  DECIMAL(10,2)     NOT NULL,
    Is_Active   BIT               NOT NULL CONSTRAINT DF_Products_Active DEFAULT 1,
    CONSTRAINT PK_Products          PRIMARY KEY (Product_ID),
    CONSTRAINT UQ_Products_Name     UNIQUE (Name),
    CONSTRAINT FK_Products_Category FOREIGN KEY (Category_ID) REFERENCES dbo.Categories (Category_ID),
    CONSTRAINT CK_Products_Cost     CHECK (Cost_Price >= 0),
    CONSTRAINT CK_Products_Price    CHECK (Sale_Price >= 0)
);

-- Many-to-many: which suppliers can supply which products
CREATE TABLE dbo.Product_Suppliers (
    Product_ID  INT NOT NULL,
    Supplier_ID INT NOT NULL,
    CONSTRAINT PK_Product_Suppliers          PRIMARY KEY (Product_ID, Supplier_ID),
    CONSTRAINT FK_ProductSuppliers_Product   FOREIGN KEY (Product_ID)  REFERENCES dbo.Products (Product_ID),
    CONSTRAINT FK_ProductSuppliers_Supplier  FOREIGN KEY (Supplier_ID) REFERENCES dbo.Suppliers (Supplier_ID)
);

-- Current stock (one row per product, single store). Created automatically by trigger.
CREATE TABLE dbo.Inventory (
    Product_ID        INT          NOT NULL,
    Quantity_In_Stock INT          NOT NULL CONSTRAINT DF_Inventory_Qty     DEFAULT 0,
    Reorder_Level     INT          NOT NULL CONSTRAINT DF_Inventory_Reorder DEFAULT 10,
    Last_Update       DATETIME2(0) NOT NULL CONSTRAINT DF_Inventory_Update  DEFAULT SYSDATETIME(),
    CONSTRAINT PK_Inventory         PRIMARY KEY (Product_ID),
    CONSTRAINT FK_Inventory_Product FOREIGN KEY (Product_ID) REFERENCES dbo.Products (Product_ID),
    CONSTRAINT CK_Inventory_Qty     CHECK (Quantity_In_Stock >= 0),   -- stock can never go negative
    CONSTRAINT CK_Inventory_Reorder CHECK (Reorder_Level >= 0)
);

-- ---------- Sales ----------
CREATE TABLE dbo.Sales (
    Sale_ID      INT IDENTITY(1,1) NOT NULL,
    Customer_ID  INT               NULL,          -- NULL = walk-in customer
    Employee_ID  INT               NOT NULL,
    Sale_Date    DATETIME2(0)      NOT NULL CONSTRAINT DF_Sales_Date   DEFAULT SYSDATETIME(),
    Total_Amount DECIMAL(12,2)     NOT NULL CONSTRAINT DF_Sales_Total  DEFAULT 0,
    Status       VARCHAR(20)      NOT NULL CONSTRAINT DF_Sales_Status DEFAULT 'Completed',
    CONSTRAINT PK_Sales          PRIMARY KEY (Sale_ID),
    CONSTRAINT FK_Sales_Customer FOREIGN KEY (Customer_ID) REFERENCES dbo.Customers (Customer_ID),
    CONSTRAINT FK_Sales_Employee FOREIGN KEY (Employee_ID) REFERENCES dbo.Employees (Employee_ID),
    CONSTRAINT CK_Sales_Total    CHECK (Total_Amount >= 0),
    CONSTRAINT CK_Sales_Status   CHECK (Status IN ('Completed', 'Cancelled'))
);

-- Unit_Price and Unit_Cost are snapshots taken at sale time (history never changes)
CREATE TABLE dbo.Sale_Details (
    Sale_ID    INT           NOT NULL,
    Product_ID INT           NOT NULL,
    Quantity   INT           NOT NULL,
    Unit_Price DECIMAL(10,2) NOT NULL,
    Unit_Cost  DECIMAL(10,2) NOT NULL,
    CONSTRAINT PK_Sale_Details    PRIMARY KEY (Sale_ID, Product_ID),
    CONSTRAINT FK_SaleDetails_Sale    FOREIGN KEY (Sale_ID)    REFERENCES dbo.Sales (Sale_ID),
    CONSTRAINT FK_SaleDetails_Product FOREIGN KEY (Product_ID) REFERENCES dbo.Products (Product_ID),
    CONSTRAINT CK_SaleDetails_Qty   CHECK (Quantity > 0),
    CONSTRAINT CK_SaleDetails_Price CHECK (Unit_Price >= 0),
    CONSTRAINT CK_SaleDetails_Cost  CHECK (Unit_Cost >= 0)
);

CREATE TABLE dbo.Sales_Returns (
    Return_ID   INT IDENTITY(1,1) NOT NULL,
    Sale_ID     INT               NOT NULL,
    Employee_ID INT               NOT NULL,
    Return_Date DATETIME2(0)      NOT NULL CONSTRAINT DF_Returns_Date DEFAULT SYSDATETIME(),
    Reason      NVARCHAR(250)     NULL,
    CONSTRAINT PK_Sales_Returns     PRIMARY KEY (Return_ID),
    CONSTRAINT FK_Returns_Sale      FOREIGN KEY (Sale_ID)     REFERENCES dbo.Sales (Sale_ID),
    CONSTRAINT FK_Returns_Employee  FOREIGN KEY (Employee_ID) REFERENCES dbo.Employees (Employee_ID)
);

CREATE TABLE dbo.Sales_Return_Details (
    Return_ID    INT           NOT NULL,
    Product_ID   INT           NOT NULL,
    Quantity     INT           NOT NULL,
    Refund_Price DECIMAL(10,2) NOT NULL,
    Is_Restocked BIT           NOT NULL CONSTRAINT DF_ReturnDetails_Restocked DEFAULT 1,  -- 0 = damaged, not put back on the shelf
    CONSTRAINT PK_Sales_Return_Details PRIMARY KEY (Return_ID, Product_ID),
    CONSTRAINT FK_ReturnDetails_Return  FOREIGN KEY (Return_ID)  REFERENCES dbo.Sales_Returns (Return_ID),
    CONSTRAINT FK_ReturnDetails_Product FOREIGN KEY (Product_ID) REFERENCES dbo.Products (Product_ID),
    CONSTRAINT CK_ReturnDetails_Qty    CHECK (Quantity > 0),
    CONSTRAINT CK_ReturnDetails_Refund CHECK (Refund_Price >= 0)
);

-- ---------- Purchasing ----------
CREATE TABLE dbo.Purchase_Orders (
    Order_ID      INT IDENTITY(1,1) NOT NULL,
    Supplier_ID   INT               NOT NULL,
    Employee_ID   INT               NOT NULL,
    Order_Date    DATETIME2(0)      NOT NULL CONSTRAINT DF_PO_Date   DEFAULT SYSDATETIME(),
    Status        VARCHAR(20)      NOT NULL CONSTRAINT DF_PO_Status DEFAULT 'Pending',
    Received_Date DATETIME2(0)      NULL,
    CONSTRAINT PK_Purchase_Orders PRIMARY KEY (Order_ID),
    CONSTRAINT FK_PO_Supplier     FOREIGN KEY (Supplier_ID) REFERENCES dbo.Suppliers (Supplier_ID),
    CONSTRAINT FK_PO_Employee     FOREIGN KEY (Employee_ID) REFERENCES dbo.Employees (Employee_ID),
    CONSTRAINT CK_PO_Status       CHECK (Status IN ('Pending', 'Received', 'Cancelled')),
    CONSTRAINT CK_PO_ReceivedDate CHECK ((Status = 'Received' AND Received_Date IS NOT NULL)
                                      OR (Status <> 'Received' AND Received_Date IS NULL))
);

CREATE TABLE dbo.Purchase_Order_Details (
    Order_ID          INT           NOT NULL,
    Product_ID        INT           NOT NULL,
    Quantity          INT           NOT NULL,
    Unit_Cost         DECIMAL(10,2) NOT NULL,
    Received_Quantity INT           NOT NULL CONSTRAINT DF_POD_Received DEFAULT 0,
    CONSTRAINT PK_Purchase_Order_Details PRIMARY KEY (Order_ID, Product_ID),
    CONSTRAINT FK_POD_Order   FOREIGN KEY (Order_ID)   REFERENCES dbo.Purchase_Orders (Order_ID),
    CONSTRAINT FK_POD_Product FOREIGN KEY (Product_ID) REFERENCES dbo.Products (Product_ID),
    CONSTRAINT CK_POD_Qty      CHECK (Quantity > 0),
    CONSTRAINT CK_POD_Cost     CHECK (Unit_Cost >= 0),
    CONSTRAINT CK_POD_Received CHECK (Received_Quantity >= 0 AND Received_Quantity <= Quantity)
);

-- ---------- Stock ledger (append-only) ----------
CREATE TABLE dbo.Stock_Movements (
    Movement_ID     INT IDENTITY(1,1) NOT NULL,
    Product_ID      INT               NOT NULL,
    Movement_Type   VARCHAR(20)      NOT NULL,
    Quantity_Change INT               NOT NULL,     -- signed: + stock in, - stock out
    Movement_Date   DATETIME2(0)      NOT NULL CONSTRAINT DF_SM_Date DEFAULT SYSDATETIME(),
    Employee_ID     INT               NOT NULL,
    Sale_ID         INT               NULL,
    Order_ID        INT               NULL,
    Return_ID       INT               NULL,
    Notes           NVARCHAR(250)     NULL,
    CONSTRAINT PK_Stock_Movements PRIMARY KEY (Movement_ID),
    CONSTRAINT FK_SM_Product  FOREIGN KEY (Product_ID) REFERENCES dbo.Products (Product_ID),
    CONSTRAINT FK_SM_Employee FOREIGN KEY (Employee_ID) REFERENCES dbo.Employees (Employee_ID),
    CONSTRAINT FK_SM_Sale     FOREIGN KEY (Sale_ID)    REFERENCES dbo.Sales (Sale_ID),
    CONSTRAINT FK_SM_Order    FOREIGN KEY (Order_ID)   REFERENCES dbo.Purchase_Orders (Order_ID),
    CONSTRAINT FK_SM_Return   FOREIGN KEY (Return_ID)  REFERENCES dbo.Sales_Returns (Return_ID),
    CONSTRAINT CK_SM_Type CHECK (Movement_Type IN ('PURCHASE_IN', 'SALE_OUT', 'SALE_CANCEL_IN', 'RETURN_IN', 'ADJUSTMENT')),
    -- the sign must match the movement type
    CONSTRAINT CK_SM_Sign CHECK (
           (Movement_Type = 'SALE_OUT' AND Quantity_Change < 0)
        OR (Movement_Type IN ('PURCHASE_IN', 'SALE_CANCEL_IN', 'RETURN_IN') AND Quantity_Change > 0)
        OR (Movement_Type = 'ADJUSTMENT' AND Quantity_Change <> 0)),
    -- every movement points to exactly the document that caused it
    CONSTRAINT CK_SM_Reference CHECK (
           (Movement_Type IN ('SALE_OUT', 'SALE_CANCEL_IN') AND Sale_ID IS NOT NULL AND Order_ID IS NULL AND Return_ID IS NULL)
        OR (Movement_Type = 'PURCHASE_IN' AND Order_ID  IS NOT NULL AND Sale_ID IS NULL AND Return_ID IS NULL)
        OR (Movement_Type = 'RETURN_IN'   AND Return_ID IS NOT NULL AND Sale_ID IS NULL AND Order_ID  IS NULL)
        OR (Movement_Type = 'ADJUSTMENT'  AND Sale_ID IS NULL AND Order_ID IS NULL AND Return_ID IS NULL AND Notes IS NOT NULL))
);

-- ---------- Audit log (append-only): who changed which master-data row, when, from what to what ----------
CREATE TABLE dbo.Audit_Log (
    Audit_ID   BIGINT IDENTITY(1,1) NOT NULL,
    Table_Name VARCHAR(60)         NOT NULL,
    Record_ID  VARCHAR(100)        NOT NULL,
    Action     VARCHAR(10)         NOT NULL,
    Old_Values NVARCHAR(MAX)        NULL,        -- JSON
    New_Values NVARCHAR(MAX)        NULL,        -- JSON
    Changed_By INT                  NULL,        -- NULL = change made directly in the database (no application user)
    Changed_At DATETIME2(0)         NOT NULL CONSTRAINT DF_Audit_At DEFAULT SYSDATETIME(),
    CONSTRAINT PK_Audit_Log       PRIMARY KEY (Audit_ID),
    CONSTRAINT FK_Audit_Employee  FOREIGN KEY (Changed_By) REFERENCES dbo.Employees (Employee_ID),
    CONSTRAINT CK_Audit_Action    CHECK (Action IN ('INSERT', 'UPDATE', 'DELETE')),
    CONSTRAINT CK_Audit_Json      CHECK ((Old_Values IS NULL OR ISJSON(Old_Values) = 1)
                                     AND (New_Values IS NULL OR ISJSON(New_Values) = 1))
);
GO

-- Salted password hash (the application never stores or compares plain passwords)
CREATE OR ALTER FUNCTION dbo.fn_HashPassword (@Password NVARCHAR(100), @Salt UNIQUEIDENTIFIER)
RETURNS VARBINARY(32)
AS
BEGIN
    RETURN HASHBYTES('SHA2_256', CONCAT(CONVERT(NVARCHAR(36), @Salt), @Password));
END
GO

/* =====================================================================
   3. INDEXES (foreign keys and common report filters)
   ===================================================================== */
CREATE INDEX IX_Employees_Manager      ON dbo.Employees (Manager_ID);
CREATE INDEX IX_Products_Category      ON dbo.Products (Category_ID);
CREATE INDEX IX_ProductSuppliers_Supp  ON dbo.Product_Suppliers (Supplier_ID);
CREATE INDEX IX_Sales_Date             ON dbo.Sales (Sale_Date) INCLUDE (Status, Total_Amount);
CREATE INDEX IX_Sales_Customer         ON dbo.Sales (Customer_ID);
CREATE INDEX IX_Sales_Employee         ON dbo.Sales (Employee_ID);
CREATE INDEX IX_SaleDetails_Product    ON dbo.Sale_Details (Product_ID);
CREATE INDEX IX_Returns_Sale           ON dbo.Sales_Returns (Sale_ID);
CREATE INDEX IX_ReturnDetails_Product  ON dbo.Sales_Return_Details (Product_ID);
CREATE INDEX IX_PO_Supplier_Status     ON dbo.Purchase_Orders (Supplier_ID, Status);
CREATE INDEX IX_POD_Product            ON dbo.Purchase_Order_Details (Product_ID);
CREATE INDEX IX_SM_Product_Date        ON dbo.Stock_Movements (Product_ID, Movement_Date);
CREATE INDEX IX_SM_Sale                ON dbo.Stock_Movements (Sale_ID)   WHERE Sale_ID   IS NOT NULL;
CREATE INDEX IX_SM_Order               ON dbo.Stock_Movements (Order_ID)  WHERE Order_ID  IS NOT NULL;
CREATE INDEX IX_SM_Return              ON dbo.Stock_Movements (Return_ID) WHERE Return_ID IS NOT NULL;
CREATE INDEX IX_Audit_ChangedAt        ON dbo.Audit_Log (Changed_At DESC);
CREATE INDEX IX_Audit_Record           ON dbo.Audit_Log (Table_Name, Record_ID);
GO

/* =====================================================================
   4. TRIGGERS
   ===================================================================== */

-- 4.1 Every new product automatically gets its Inventory row (quantity 0)
CREATE OR ALTER TRIGGER dbo.trg_Products_CreateInventory
ON dbo.Products
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    INSERT dbo.Inventory (Product_ID)
    SELECT Product_ID FROM inserted;
END
GO

-- 4.2 Every ledger row is applied to Inventory inside the same transaction.
--     If it would make stock negative, CK_Inventory_Qty fails and everything rolls back.
CREATE OR ALTER TRIGGER dbo.trg_StockMovements_ApplyToInventory
ON dbo.Stock_Movements
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE inv
       SET inv.Quantity_In_Stock = inv.Quantity_In_Stock + d.Delta,
           inv.Last_Update       = SYSDATETIME()
      FROM dbo.Inventory AS inv
      JOIN (SELECT Product_ID, SUM(Quantity_Change) AS Delta
              FROM inserted
             GROUP BY Product_ID) AS d
        ON d.Product_ID = inv.Product_ID;
END
GO

-- 4.3 The ledger is append-only: no UPDATE, no DELETE (corrections = a reversing movement)
CREATE OR ALTER TRIGGER dbo.trg_StockMovements_Immutable
ON dbo.Stock_Movements
INSTEAD OF UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    THROW 50001, N'Stock_Movements is an append-only ledger: rows cannot be updated or deleted. Insert a reversing movement instead.', 1;
END
GO

-- 4.4 Quantity_In_Stock may only change through trg_StockMovements_ApplyToInventory
CREATE OR ALTER TRIGGER dbo.trg_Inventory_GuardQuantity
ON dbo.Inventory
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF UPDATE(Quantity_In_Stock)
       AND TRIGGER_NESTLEVEL(OBJECT_ID(N'dbo.trg_StockMovements_ApplyToInventory'), N'AFTER', N'DML') = 0
    BEGIN
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW 50002, N'Quantity_In_Stock cannot be edited directly. Insert a Stock_Movements row instead (type ADJUSTMENT).', 1;
    END
END
GO

-- 4.5 The audit log is append-only as well
CREATE OR ALTER TRIGGER dbo.trg_AuditLog_Immutable
ON dbo.Audit_Log
INSTEAD OF UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    THROW 50003, N'Audit_Log is append-only: rows cannot be updated or deleted.', 1;
END
GO

/* 4.6 Audit triggers.
   The acting employee comes from SESSION_CONTEXT('Actor_ID'), which the
   application sets once after login (sp_set_session_context). A change made directly in SSMS has no
   actor, so Changed_By stays NULL and the dashboard shows "(direct DB edit)".
   UPDATE rows are logged only when a value really changed (EXCEPT is NULL-safe).
   Password hash / salt are never written to the log. */

CREATE OR ALTER TRIGGER dbo.trg_Products_Audit
ON dbo.Products
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @actor INT = TRY_CAST(SESSION_CONTEXT(N'Actor_ID') AS INT);
    INSERT dbo.Audit_Log (Table_Name, Record_ID, Action, Old_Values, New_Values, Changed_By)
    SELECT 'Products',
           CAST(COALESCE(i.Product_ID, d.Product_ID) AS VARCHAR(100)),
           CASE WHEN d.Product_ID IS NULL THEN 'INSERT' WHEN i.Product_ID IS NULL THEN 'DELETE' ELSE 'UPDATE' END,
           CASE WHEN d.Product_ID IS NULL THEN NULL ELSE
                (SELECT d.Product_ID AS Product_ID, d.Name AS Name, d.Category_ID AS Category_ID,
                        d.Cost_Price AS Cost_Price, d.Sale_Price AS Sale_Price, d.Is_Active AS Is_Active
                 FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) END,
           CASE WHEN i.Product_ID IS NULL THEN NULL ELSE
                (SELECT i.Product_ID AS Product_ID, i.Name AS Name, i.Category_ID AS Category_ID,
                        i.Cost_Price AS Cost_Price, i.Sale_Price AS Sale_Price, i.Is_Active AS Is_Active
                 FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) END,
           @actor
      FROM inserted AS i
      FULL JOIN deleted AS d ON d.Product_ID = i.Product_ID
     WHERE d.Product_ID IS NULL OR i.Product_ID IS NULL
        OR EXISTS (SELECT i.Name, i.Category_ID, i.Cost_Price, i.Sale_Price, i.Is_Active
                   EXCEPT
                   SELECT d.Name, d.Category_ID, d.Cost_Price, d.Sale_Price, d.Is_Active);
END
GO

CREATE OR ALTER TRIGGER dbo.trg_Employees_Audit
ON dbo.Employees
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @actor INT = TRY_CAST(SESSION_CONTEXT(N'Actor_ID') AS INT);
    INSERT dbo.Audit_Log (Table_Name, Record_ID, Action, Old_Values, New_Values, Changed_By)
    SELECT 'Employees',
           CAST(COALESCE(i.Employee_ID, d.Employee_ID) AS VARCHAR(100)),
           CASE WHEN d.Employee_ID IS NULL THEN 'INSERT' WHEN i.Employee_ID IS NULL THEN 'DELETE' ELSE 'UPDATE' END,
           CASE WHEN d.Employee_ID IS NULL THEN NULL ELSE
                (SELECT d.Employee_ID AS Employee_ID, d.Name AS Name, d.Phone AS Phone, d.Email AS Email, d.Role AS Role,
                        d.Manager_ID AS Manager_ID, d.Username AS Username, d.Is_Active AS Is_Active
                 FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) END,
           CASE WHEN i.Employee_ID IS NULL THEN NULL ELSE
                (SELECT i.Employee_ID AS Employee_ID, i.Name AS Name, i.Phone AS Phone, i.Email AS Email, i.Role AS Role,
                        i.Manager_ID AS Manager_ID, i.Username AS Username, i.Is_Active AS Is_Active
                 FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) END,
           @actor
      FROM inserted AS i
      FULL JOIN deleted AS d ON d.Employee_ID = i.Employee_ID
     WHERE d.Employee_ID IS NULL OR i.Employee_ID IS NULL
        OR EXISTS (SELECT i.Name, i.Phone, i.Email, i.Role, i.Manager_ID, i.Username, i.Is_Active
                   EXCEPT
                   SELECT d.Name, d.Phone, d.Email, d.Role, d.Manager_ID, d.Username, d.Is_Active);
END
GO

CREATE OR ALTER TRIGGER dbo.trg_Suppliers_Audit
ON dbo.Suppliers
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @actor INT = TRY_CAST(SESSION_CONTEXT(N'Actor_ID') AS INT);
    INSERT dbo.Audit_Log (Table_Name, Record_ID, Action, Old_Values, New_Values, Changed_By)
    SELECT 'Suppliers',
           CAST(COALESCE(i.Supplier_ID, d.Supplier_ID) AS VARCHAR(100)),
           CASE WHEN d.Supplier_ID IS NULL THEN 'INSERT' WHEN i.Supplier_ID IS NULL THEN 'DELETE' ELSE 'UPDATE' END,
           CASE WHEN d.Supplier_ID IS NULL THEN NULL ELSE
                (SELECT d.Supplier_ID AS Supplier_ID, d.Name AS Name, d.Phone AS Phone, d.Email AS Email
                 FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) END,
           CASE WHEN i.Supplier_ID IS NULL THEN NULL ELSE
                (SELECT i.Supplier_ID AS Supplier_ID, i.Name AS Name, i.Phone AS Phone, i.Email AS Email
                 FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) END,
           @actor
      FROM inserted AS i
      FULL JOIN deleted AS d ON d.Supplier_ID = i.Supplier_ID
     WHERE d.Supplier_ID IS NULL OR i.Supplier_ID IS NULL
        OR EXISTS (SELECT i.Name, i.Phone, i.Email EXCEPT SELECT d.Name, d.Phone, d.Email);
END
GO

CREATE OR ALTER TRIGGER dbo.trg_Customers_Audit
ON dbo.Customers
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @actor INT = TRY_CAST(SESSION_CONTEXT(N'Actor_ID') AS INT);
    INSERT dbo.Audit_Log (Table_Name, Record_ID, Action, Old_Values, New_Values, Changed_By)
    SELECT 'Customers',
           CAST(COALESCE(i.Customer_ID, d.Customer_ID) AS VARCHAR(100)),
           CASE WHEN d.Customer_ID IS NULL THEN 'INSERT' WHEN i.Customer_ID IS NULL THEN 'DELETE' ELSE 'UPDATE' END,
           CASE WHEN d.Customer_ID IS NULL THEN NULL ELSE
                (SELECT d.Customer_ID AS Customer_ID, d.Name AS Name, d.Phone AS Phone, d.Email AS Email
                 FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) END,
           CASE WHEN i.Customer_ID IS NULL THEN NULL ELSE
                (SELECT i.Customer_ID AS Customer_ID, i.Name AS Name, i.Phone AS Phone, i.Email AS Email
                 FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) END,
           @actor
      FROM inserted AS i
      FULL JOIN deleted AS d ON d.Customer_ID = i.Customer_ID
     WHERE d.Customer_ID IS NULL OR i.Customer_ID IS NULL
        OR EXISTS (SELECT i.Name, i.Phone, i.Email EXCEPT SELECT d.Name, d.Phone, d.Email);
END
GO

-- Inventory: only a change of Reorder_Level is audited (quantities are already in the stock ledger)
CREATE OR ALTER TRIGGER dbo.trg_Inventory_Audit
ON dbo.Inventory
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT UPDATE(Reorder_Level) RETURN;
    DECLARE @actor INT = TRY_CAST(SESSION_CONTEXT(N'Actor_ID') AS INT);
    INSERT dbo.Audit_Log (Table_Name, Record_ID, Action, Old_Values, New_Values, Changed_By)
    SELECT 'Inventory', CAST(i.Product_ID AS VARCHAR(100)), 'UPDATE',
           (SELECT d.Product_ID AS Product_ID, d.Reorder_Level AS Reorder_Level FOR JSON PATH, WITHOUT_ARRAY_WRAPPER),
           (SELECT i.Product_ID AS Product_ID, i.Reorder_Level AS Reorder_Level FOR JSON PATH, WITHOUT_ARRAY_WRAPPER),
           @actor
      FROM inserted AS i
      JOIN deleted  AS d ON d.Product_ID = i.Product_ID
     WHERE i.Reorder_Level <> d.Reorder_Level;
END
GO

/* =====================================================================
   5. LOGIN FUNCTION
      There are no stored procedures. The application sends plain SELECT /
      INSERT / UPDATE statements and wraps every business operation (a sale,
      a return, a purchase receipt ...) in ONE transaction:
          BEGIN TRANSACTION ... COMMIT   (or ROLLBACK when anything fails)
      The database itself still protects the data: constraints, the stock
      triggers (section 4) and the permissions in Retail_Inventory_DCL.sql.
   ===================================================================== */

-- Returns the employee row when username + password match (no row = wrong login)
CREATE OR ALTER FUNCTION dbo.fn_Login (@Username VARCHAR(50), @Password NVARCHAR(100))
RETURNS TABLE
AS
RETURN
    SELECT Employee_ID, Name, Role, Manager_ID
      FROM dbo.Employees
     WHERE Username = @Username
       AND Is_Active = 1
       AND Password_Hash = dbo.fn_HashPassword(@Password, Password_Salt);
GO

/* =====================================================================
   6. VIEWS
   ===================================================================== */

-- Current stock with prices, value and reorder flag (manager-level: shows cost)
CREATE OR ALTER VIEW dbo.vw_CurrentStock
AS
SELECT p.Product_ID,
       p.Name                                   AS Product_Name,
       c.Name                                   AS Category_Name,
       p.Cost_Price,
       p.Sale_Price,
       inv.Quantity_In_Stock,
       inv.Reorder_Level,
       CAST(inv.Quantity_In_Stock * p.Cost_Price AS DECIMAL(14,2)) AS Stock_Value,
       CASE WHEN inv.Quantity_In_Stock <= inv.Reorder_Level THEN 1 ELSE 0 END AS Needs_Reorder,
       inv.Last_Update,
       p.Is_Active
  FROM dbo.Products   AS p
  JOIN dbo.Categories AS c   ON c.Category_ID = p.Category_ID
  JOIN dbo.Inventory  AS inv ON inv.Product_ID = p.Product_ID;
GO

-- Product list for staff: selling price and quantity, NO cost price
CREATE OR ALTER VIEW dbo.vw_ProductCatalog
AS
SELECT p.Product_ID,
       p.Name       AS Product_Name,
       c.Name       AS Category_Name,
       p.Sale_Price,
       inv.Quantity_In_Stock,
       p.Is_Active
  FROM dbo.Products   AS p
  JOIN dbo.Categories AS c   ON c.Category_ID = p.Category_ID
  JOIN dbo.Inventory  AS inv ON inv.Product_ID = p.Product_ID;
GO

CREATE OR ALTER VIEW dbo.vw_CustomerList
AS
SELECT Customer_ID, Name, Phone, Email FROM dbo.Customers;
GO

CREATE OR ALTER VIEW dbo.vw_SupplierList
AS
SELECT Supplier_ID, Name, Phone, Email FROM dbo.Suppliers;
GO

CREATE OR ALTER VIEW dbo.vw_PurchaseOrderSummary
AS
SELECT po.Order_ID,
       s.Name  AS Supplier_Name,
       e.Name  AS Employee_Name,
       po.Order_Date,
       po.Status,
       po.Received_Date,
       COUNT(*)                          AS Lines,
       SUM(d.Quantity * d.Unit_Cost)     AS Total_Cost
  FROM dbo.Purchase_Orders AS po
  JOIN dbo.Suppliers AS s ON s.Supplier_ID = po.Supplier_ID
  JOIN dbo.Employees AS e ON e.Employee_ID = po.Employee_ID
  JOIN dbo.Purchase_Order_Details AS d ON d.Order_ID = po.Order_ID
 GROUP BY po.Order_ID, s.Name, e.Name, po.Order_Date, po.Status, po.Received_Date;
GO

-- Products at or below their reorder level
CREATE OR ALTER VIEW dbo.vw_LowStock
AS
SELECT Product_ID, Product_Name, Category_Name, Quantity_In_Stock, Reorder_Level,
       Reorder_Level - Quantity_In_Stock AS Shortage
  FROM dbo.vw_CurrentStock
 WHERE Needs_Reorder = 1 AND Is_Active = 1;
GO

-- One row per sold product line, net of returns, completed sales only
CREATE OR ALTER VIEW dbo.vw_SalesProfit
AS
SELECT s.Sale_ID,
       s.Sale_Date,
       s.Employee_ID,
       p.Product_ID,
       p.Name                                   AS Product_Name,
       c.Name                                   AS Category_Name,
       sd.Quantity                              AS Qty_Sold,
       ISNULL(rt.Qty_Returned, 0)               AS Qty_Returned,
       sd.Quantity - ISNULL(rt.Qty_Returned, 0) AS Net_Qty,
       (sd.Quantity - ISNULL(rt.Qty_Returned, 0)) * sd.Unit_Price                  AS Net_Revenue,
       (sd.Quantity - ISNULL(rt.Qty_Returned, 0)) * sd.Unit_Cost                   AS Net_Cost,
       (sd.Quantity - ISNULL(rt.Qty_Returned, 0)) * (sd.Unit_Price - sd.Unit_Cost) AS Net_Profit
  FROM dbo.Sales        AS s
  JOIN dbo.Sale_Details AS sd ON sd.Sale_ID = s.Sale_ID
  JOIN dbo.Products     AS p  ON p.Product_ID = sd.Product_ID
  JOIN dbo.Categories   AS c  ON c.Category_ID = p.Category_ID
 OUTER APPLY (SELECT SUM(rd.Quantity) AS Qty_Returned
                FROM dbo.Sales_Returns AS r
                JOIN dbo.Sales_Return_Details AS rd ON rd.Return_ID = r.Return_ID
               WHERE r.Sale_ID = s.Sale_ID AND rd.Product_ID = sd.Product_ID) AS rt
 WHERE s.Status = 'Completed';
GO

-- Daily revenue / cost / profit
CREATE OR ALTER VIEW dbo.vw_DailySales
AS
SELECT CAST(Sale_Date AS DATE)      AS Sale_Day,
       COUNT(DISTINCT Sale_ID)      AS Sales_Count,
       SUM(Net_Revenue)             AS Revenue,
       SUM(Net_Cost)                AS Cost,
       SUM(Net_Profit)              AS Profit
  FROM dbo.vw_SalesProfit
 GROUP BY CAST(Sale_Date AS DATE);
GO

-- Monthly revenue / profit (dashboard chart)
CREATE OR ALTER VIEW dbo.vw_MonthlySales
AS
SELECT DATEFROMPARTS(YEAR(Sale_Date), MONTH(Sale_Date), 1) AS Month_Start,
       COUNT(DISTINCT Sale_ID)                              AS Sales_Count,
       SUM(Net_Revenue)                                     AS Revenue,
       SUM(Net_Profit)                                      AS Profit
  FROM dbo.vw_SalesProfit
 GROUP BY DATEFROMPARTS(YEAR(Sale_Date), MONTH(Sale_Date), 1);
GO

-- Best sellers
CREATE OR ALTER VIEW dbo.vw_TopProducts
AS
SELECT Product_ID, Product_Name, Category_Name,
       SUM(Net_Qty)     AS Units_Sold,
       SUM(Net_Revenue) AS Revenue,
       SUM(Net_Profit)  AS Profit
  FROM dbo.vw_SalesProfit
 GROUP BY Product_ID, Product_Name, Category_Name;
GO

-- Readable ledger (audit trail of stock)
CREATE OR ALTER VIEW dbo.vw_StockLedger
AS
SELECT m.Movement_ID, m.Movement_Date, p.Name AS Product_Name, m.Movement_Type, m.Quantity_Change,
       e.Name AS Employee_Name, m.Sale_ID, m.Order_ID, m.Return_ID, m.Notes
  FROM dbo.Stock_Movements AS m
  JOIN dbo.Products  AS p ON p.Product_ID  = m.Product_ID
  JOIN dbo.Employees AS e ON e.Employee_ID = m.Employee_ID;
GO

-- Integrity check: Inventory must equal the sum of the ledger. Any row here = a problem.
CREATE OR ALTER VIEW dbo.vw_StockReconciliation
AS
SELECT inv.Product_ID,
       inv.Quantity_In_Stock                       AS Inventory_Qty,
       ISNULL(l.Ledger_Qty, 0)                     AS Ledger_Qty,
       inv.Quantity_In_Stock - ISNULL(l.Ledger_Qty, 0) AS Difference
  FROM dbo.Inventory AS inv
  LEFT JOIN (SELECT Product_ID, SUM(Quantity_Change) AS Ledger_Qty
               FROM dbo.Stock_Movements GROUP BY Product_ID) AS l
         ON l.Product_ID = inv.Product_ID
 WHERE inv.Quantity_In_Stock <> ISNULL(l.Ledger_Qty, 0);
GO

-- Team overview (self-join): every employee with his manager and his sales
CREATE OR ALTER VIEW dbo.vw_TeamOverview
AS
SELECT e.Employee_ID,
       e.Name                    AS Employee_Name,
       e.Phone,
       e.Email,
       e.Role,
       e.Username,
       e.Is_Active,
       e.Manager_ID,
       m.Name                    AS Manager_Name,
       ISNULL(s.Sales_Count, 0)  AS Sales_Count,
       ISNULL(s.Revenue, 0)      AS Revenue
  FROM dbo.Employees AS e
  LEFT JOIN dbo.Employees AS m ON m.Employee_ID = e.Manager_ID
  LEFT JOIN (SELECT Employee_ID, COUNT(*) AS Sales_Count, SUM(Total_Amount) AS Revenue
               FROM dbo.Sales WHERE Status = 'Completed' GROUP BY Employee_ID) AS s
         ON s.Employee_ID = e.Employee_ID;
GO

-- Dashboard: one row of headline numbers
CREATE OR ALTER VIEW dbo.vw_DashboardKPIs
AS
SELECT
    (SELECT ISNULL(SUM(Revenue), 0)     FROM dbo.vw_DailySales WHERE Sale_Day = CAST(SYSDATETIME() AS DATE)) AS Today_Revenue,
    (SELECT ISNULL(SUM(Profit), 0)      FROM dbo.vw_DailySales WHERE Sale_Day = CAST(SYSDATETIME() AS DATE)) AS Today_Profit,
    (SELECT ISNULL(SUM(Sales_Count), 0) FROM dbo.vw_DailySales WHERE Sale_Day = CAST(SYSDATETIME() AS DATE)) AS Today_Sales,
    (SELECT ISNULL(SUM(Revenue), 0)     FROM dbo.vw_MonthlySales
      WHERE Month_Start = DATEFROMPARTS(YEAR(SYSDATETIME()), MONTH(SYSDATETIME()), 1))                       AS Month_Revenue,
    (SELECT ISNULL(SUM(Profit), 0)      FROM dbo.vw_MonthlySales
      WHERE Month_Start = DATEFROMPARTS(YEAR(SYSDATETIME()), MONTH(SYSDATETIME()), 1))                       AS Month_Profit,
    (SELECT COUNT(*) FROM dbo.vw_LowStock)                                                                   AS Low_Stock_Items,
    (SELECT COUNT(*) FROM dbo.Purchase_Orders WHERE Status = 'Pending')                                     AS Pending_Orders,
    (SELECT ISNULL(SUM(Stock_Value), 0) FROM dbo.vw_CurrentStock WHERE Is_Active = 1)                        AS Stock_Value,
    (SELECT COUNT(*) FROM dbo.Audit_Log WHERE Changed_At >= DATEADD(HOUR, -24, SYSDATETIME()))               AS Changes_Last_24h;
GO

-- Dashboard: live feed of what changed in the database (stock movements + data edits)
CREATE OR ALTER VIEW dbo.vw_RecentActivity
AS
SELECT m.Movement_Date AS Event_Time,
       'Stock'        AS Source,
       m.Movement_Type AS Action,
       CONCAT(p.Name, N' (', CASE WHEN m.Quantity_Change > 0 THEN N'+' ELSE N'' END, m.Quantity_Change, N')') AS Details,
       e.Name          AS By_Employee
  FROM dbo.Stock_Movements AS m
  JOIN dbo.Products  AS p ON p.Product_ID  = m.Product_ID
  JOIN dbo.Employees AS e ON e.Employee_ID = m.Employee_ID
UNION ALL
SELECT a.Changed_At,
       'Data change',
       CONCAT(a.Action, N' ', a.Table_Name),
       CONCAT(N'#', a.Record_ID, N': ', ISNULL(a.Old_Values, N''), N' -> ', ISNULL(a.New_Values, N'')),
       ISNULL(e.Name, N'(direct DB edit)')
  FROM dbo.Audit_Log AS a
  LEFT JOIN dbo.Employees AS e ON e.Employee_ID = a.Changed_By;
GO

/* =====================================================================
   7. DML - SAMPLE DATA  (plain INSERT / UPDATE statements)
      Demo password for every employee: Pass@123  (change it!)
      Hierarchy:  Ahmed (Manager)
                    |- Layla (Manager)
                    |     `- Mona (Staff, cashier)
                    `- Omar (Staff, warehouse)
      Employee ids: 1 Ahmed, 2 Layla, 3 Mona, 4 Omar
   ===================================================================== */

-- Employees. Only the salted hash of the password is stored.
DECLARE @pw NVARCHAR(100) = N'Pass@123';
DECLARE @s1 UNIQUEIDENTIFIER = NEWID(), @s2 UNIQUEIDENTIFIER = NEWID(),
        @s3 UNIQUEIDENTIFIER = NEWID(), @s4 UNIQUEIDENTIFIER = NEWID();

INSERT dbo.Employees (Name, Phone, Email, Role, Manager_ID, Username, Password_Hash, Password_Salt)
VALUES (N'Ahmed Hassan', '01000000001', 'ahmed.hassan@retailstore.example.com', 'Manager', NULL, 'ahmed',
        dbo.fn_HashPassword(@pw, @s1), @s1);                                    -- top of the hierarchy

INSERT dbo.Employees (Name, Phone, Email, Role, Manager_ID, Username, Password_Hash, Password_Salt)
VALUES (N'Layla Samir', '01000000002', 'layla.samir@retailstore.example.com', 'Manager', 1, 'layla',
        dbo.fn_HashPassword(@pw, @s2), @s2);

INSERT dbo.Employees (Name, Phone, Email, Role, Manager_ID, Username, Password_Hash, Password_Salt)
VALUES (N'Mona Ali',    '01000000003', 'mona.ali@retailstore.example.com',    'Staff',   2, 'mona',
        dbo.fn_HashPassword(@pw, @s3), @s3),
       (N'Omar Khaled', '01000000004', 'omar.khaled@retailstore.example.com', 'Staff',   1, 'omar',
        dbo.fn_HashPassword(@pw, @s4), @s4);
GO

-- From here on Employee 1 (Ahmed) is the acting user, so Audit_Log records him
EXEC sys.sp_set_session_context @key = N'Actor_ID', @value = 1;

INSERT dbo.Categories (Name) VALUES (N'Beverages'), (N'Snacks'), (N'Dairy'), (N'Cleaning');

INSERT dbo.Suppliers (Name, Phone, Email) VALUES
    (N'Nile Beverages', '01100000001', 'sales@nilebev.example.com'),
    (N'Delta Foods',    '01100000002', 'orders@deltafoods.example.com'),
    (N'CleanCo',        '01100000003', 'info@cleanco.example.com');

INSERT dbo.Customers (Name, Phone, Email) VALUES
    (N'Sara Mahmoud',  '01200000001', 'sara@example.com'),
    (N'Youssef Adel',  '01200000002', NULL),
    (N'Hana Ibrahim',  '01200000003', 'hana@example.com');

INSERT dbo.Products (Name, Category_ID, Cost_Price, Sale_Price) VALUES
    (N'Mineral Water 1.5L', 1,  5.00,  7.00),
    (N'Orange Juice 1L',    1, 22.00, 30.00),
    (N'Potato Chips',       2,  8.00, 12.00),
    (N'Chocolate Bar',      2, 10.00, 15.00),
    (N'Milk 1L',            3, 28.00, 35.00),
    (N'Yogurt Cup',         3,  6.00,  9.00),
    (N'Dish Soap',          4, 25.00, 38.00),
    (N'Floor Cleaner',      4, 30.00, 45.00);

INSERT dbo.Product_Suppliers (Product_ID, Supplier_ID) VALUES
    (1,1), (2,1),
    (1,2), (3,2), (4,2), (5,2), (6,2),     -- water is supplied by two suppliers (many-to-many)
    (7,3), (8,3);

-- reorder levels (each product already has an Inventory row, created by a trigger)
UPDATE dbo.Inventory SET Reorder_Level = 15 WHERE Product_ID IN (1, 2, 3, 4, 5, 6, 7);
UPDATE dbo.Inventory SET Reorder_Level = 25 WHERE Product_ID = 8;
GO

-- Purchase orders (Omar creates 1-3 and receives them, order 4 stays Pending)
INSERT dbo.Purchase_Orders (Supplier_ID, Employee_ID) VALUES (1, 4), (2, 4), (3, 4), (1, 1);

INSERT dbo.Purchase_Order_Details (Order_ID, Product_ID, Quantity, Unit_Cost) VALUES
    (1, 1, 100,  5.00), (1, 2,  50, 22.00),
    (2, 3,  80,  8.00), (2, 4,  60, 10.00), (2, 5, 40, 28.00), (2, 6, 100, 6.00),
    (3, 7,  30, 25.00), (3, 8,  20, 30.00),
    (4, 1, 200,  5.00);

-- Receiving an order = three statements in one transaction:
BEGIN TRANSACTION;
    UPDATE dbo.Purchase_Order_Details SET Received_Quantity = Quantity WHERE Order_ID IN (1, 2, 3);

    INSERT dbo.Stock_Movements (Product_ID, Movement_Type, Quantity_Change, Employee_ID, Order_ID)
    SELECT Product_ID, 'PURCHASE_IN', Quantity, 4, Order_ID
      FROM dbo.Purchase_Order_Details WHERE Order_ID IN (1, 2, 3);       -- the trigger raises Inventory

    UPDATE dbo.Purchase_Orders SET Status = 'Received', Received_Date = SYSDATETIME() WHERE Order_ID IN (1, 2, 3);
COMMIT TRANSACTION;
GO

-- Sales by Mona (employee 3). Sale 2 is a walk-in customer (Customer_ID NULL).
BEGIN TRANSACTION;
    INSERT dbo.Sales (Customer_ID, Employee_ID) VALUES (1, 3), (NULL, 3), (2, 3);

    -- price and cost are copied from the product at this moment
    INSERT dbo.Sale_Details (Sale_ID, Product_ID, Quantity, Unit_Price, Unit_Cost)
    SELECT v.Sale_ID, v.Product_ID, v.Qty, p.Sale_Price, p.Cost_Price
      FROM (VALUES (1,1,3), (1,3,2), (1,5,1), (2,2,2), (2,4,5), (3,7,1), (3,6,6)) AS v (Sale_ID, Product_ID, Qty)
      JOIN dbo.Products AS p ON p.Product_ID = v.Product_ID;

    INSERT dbo.Stock_Movements (Product_ID, Movement_Type, Quantity_Change, Employee_ID, Sale_ID)
    SELECT Product_ID, 'SALE_OUT', -Quantity, 3, Sale_ID FROM dbo.Sale_Details;

    UPDATE s
       SET Total_Amount = (SELECT SUM(d.Quantity * d.Unit_Price) FROM dbo.Sale_Details AS d WHERE d.Sale_ID = s.Sale_ID)
      FROM dbo.Sales AS s;
COMMIT TRANSACTION;
GO

-- A customer returns 1 Potato Chips from sale 1 (goes back on the shelf)
BEGIN TRANSACTION;
    INSERT dbo.Sales_Returns (Sale_ID, Employee_ID, Reason) VALUES (1, 3, N'Customer changed mind');

    INSERT dbo.Sales_Return_Details (Return_ID, Product_ID, Quantity, Refund_Price, Is_Restocked)
    SELECT 1, Product_ID, 1, Unit_Price, 1 FROM dbo.Sale_Details WHERE Sale_ID = 1 AND Product_ID = 3;

    INSERT dbo.Stock_Movements (Product_ID, Movement_Type, Quantity_Change, Employee_ID, Return_ID, Notes)
    VALUES (3, 'RETURN_IN', 1, 3, 1, N'Customer changed mind');
COMMIT TRANSACTION;
GO

-- Ahmed cancels sale 3 (stock goes back) and corrects damaged stock
BEGIN TRANSACTION;
    UPDATE dbo.Sales SET Status = 'Cancelled' WHERE Sale_ID = 3;

    INSERT dbo.Stock_Movements (Product_ID, Movement_Type, Quantity_Change, Employee_ID, Sale_ID, Notes)
    SELECT Product_ID, 'SALE_CANCEL_IN', Quantity, 1, Sale_ID, N'Wrong customer'
      FROM dbo.Sale_Details WHERE Sale_ID = 3;
COMMIT TRANSACTION;

INSERT dbo.Stock_Movements (Product_ID, Movement_Type, Quantity_Change, Employee_ID, Notes)
VALUES (6, 'ADJUSTMENT', -2, 1, N'Damaged in storage');
GO

-- manager edits (these appear in Audit_Log and on the dashboard)
UPDATE dbo.Products SET Sale_Price = 32.00 WHERE Product_ID = 2;               -- Ahmed raises a price

EXEC sys.sp_set_session_context @key = N'Actor_ID', @value = 2;                -- now Layla is the acting user
UPDATE dbo.Employees SET Phone = '01099999999' WHERE Employee_ID = 3 AND Manager_ID = 2;   -- Layla edits her direct report Mona
GO
