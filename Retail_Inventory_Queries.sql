/* =====================================================================
   Retail & Inventory Management System  -  SQL queries
   Run AFTER Retail_Inventory_DB.sql (uses its sample data).

     A. JOINs        (inner, left, anti-join, multi-table, self, full, cross)
     B. Subqueries   (scalar, IN, EXISTS / NOT EXISTS, correlated, derived table, ANY / ALL)
     C. Aggregation  (GROUP BY, HAVING, ROLLUP)
     D. CTEs         (simple + recursive organisation chart)
     E. Window functions (RANK, running total, LAG, share of total)
     F. Set operators (UNION, INTERSECT, EXCEPT)
     G. DML with joins and subqueries (inside a transaction that is rolled back)
   ===================================================================== */
USE RetailInventoryDB;
GO

/* =====================================================================
   A. JOINS
   ===================================================================== */

-- A1. INNER JOIN: every product with its category and current stock
SELECT p.Product_ID, p.Name AS Product, c.Name AS Category, i.Quantity_In_Stock, i.Reorder_Level
  FROM dbo.Products   AS p
  INNER JOIN dbo.Categories AS c ON c.Category_ID = p.Category_ID
  INNER JOIN dbo.Inventory  AS i ON i.Product_ID  = p.Product_ID
 ORDER BY c.Name, p.Name;

-- A2. LEFT JOIN: all customers, including those who never bought anything
SELECT c.Customer_ID, c.Name AS Customer,
       COUNT(s.Sale_ID)                AS Completed_Sales,
       ISNULL(SUM(s.Total_Amount), 0)  AS Total_Spent
  FROM dbo.Customers AS c
  LEFT JOIN dbo.Sales AS s ON s.Customer_ID = c.Customer_ID AND s.Status = N'Completed'
 GROUP BY c.Customer_ID, c.Name
 ORDER BY Total_Spent DESC;

-- A3. LEFT JOIN + IS NULL (anti-join): products that were never sold
SELECT p.Product_ID, p.Name
  FROM dbo.Products AS p
  LEFT JOIN dbo.Sale_Details AS sd ON sd.Product_ID = p.Product_ID
 WHERE sd.Product_ID IS NULL;

-- A4. Five tables: a full invoice (sale, cashier, customer, lines, products)
SELECT s.Sale_ID, s.Sale_Date, e.Name AS Cashier, ISNULL(c.Name, N'Walk-in') AS Customer,
       p.Name AS Product, sd.Quantity, sd.Unit_Price, sd.Quantity * sd.Unit_Price AS Line_Total
  FROM dbo.Sales        AS s
  JOIN dbo.Employees    AS e  ON e.Employee_ID = s.Employee_ID
  LEFT JOIN dbo.Customers AS c ON c.Customer_ID = s.Customer_ID
  JOIN dbo.Sale_Details AS sd ON sd.Sale_ID = s.Sale_ID
  JOIN dbo.Products     AS p  ON p.Product_ID = sd.Product_ID
 ORDER BY s.Sale_ID, p.Name;

-- A5. SELF JOIN: every employee with his manager (Employees.Manager_ID -> Employees.Employee_ID)
SELECT e.Employee_ID, e.Name AS Employee, e.Role, ISNULL(m.Name, N'(top of hierarchy)') AS Manager
  FROM dbo.Employees AS e
  LEFT JOIN dbo.Employees AS m ON m.Employee_ID = e.Manager_ID
 ORDER BY e.Employee_ID;

-- A6. SELF JOIN: managers and how many people report directly to each
SELECT m.Name AS Manager, COUNT(e.Employee_ID) AS Direct_Reports
  FROM dbo.Employees AS m
  LEFT JOIN dbo.Employees AS e ON e.Manager_ID = m.Employee_ID
 WHERE m.Role = N'Manager'
 GROUP BY m.Name;

-- A7. Many-to-many: which supplier can supply which product (through Product_Suppliers)
SELECT p.Name AS Product, s.Name AS Supplier
  FROM dbo.Product_Suppliers AS ps
  JOIN dbo.Products  AS p ON p.Product_ID  = ps.Product_ID
  JOIN dbo.Suppliers AS s ON s.Supplier_ID = ps.Supplier_ID
 ORDER BY p.Name, s.Name;

-- A8. FULL OUTER JOIN: categories with no products and products with no category (if any)
SELECT c.Name AS Category, p.Name AS Product
  FROM dbo.Categories AS c
  FULL OUTER JOIN dbo.Products AS p ON p.Category_ID = c.Category_ID
 ORDER BY c.Name, p.Name;

-- A9. CROSS JOIN: every employee paired with every category (e.g. to plan who audits which shelf)
SELECT e.Name AS Employee, c.Name AS Category
  FROM dbo.Employees AS e
  CROSS JOIN dbo.Categories AS c
 WHERE e.Role = N'Staff'
 ORDER BY e.Name, c.Name;

-- A10. Purchase orders with supplier, employee and totals
SELECT po.Order_ID, s.Name AS Supplier, e.Name AS Ordered_By, po.Status,
       SUM(d.Quantity * d.Unit_Cost) AS Order_Total
  FROM dbo.Purchase_Orders AS po
  JOIN dbo.Suppliers AS s ON s.Supplier_ID = po.Supplier_ID
  JOIN dbo.Employees AS e ON e.Employee_ID = po.Employee_ID
  JOIN dbo.Purchase_Order_Details AS d ON d.Order_ID = po.Order_ID
 GROUP BY po.Order_ID, s.Name, e.Name, po.Status
 ORDER BY po.Order_ID;
GO

/* =====================================================================
   B. SUBQUERIES
   ===================================================================== */

-- B1. Scalar subquery: products priced above the average selling price
SELECT Name, Sale_Price
  FROM dbo.Products
 WHERE Sale_Price > (SELECT AVG(Sale_Price) FROM dbo.Products)
 ORDER BY Sale_Price DESC;

-- B2. IN: customers who bought something from the Dairy category
SELECT Customer_ID, Name
  FROM dbo.Customers
 WHERE Customer_ID IN (SELECT s.Customer_ID
                         FROM dbo.Sales AS s
                         JOIN dbo.Sale_Details AS sd ON sd.Sale_ID = s.Sale_ID
                         JOIN dbo.Products     AS p  ON p.Product_ID = sd.Product_ID
                         JOIN dbo.Categories   AS c  ON c.Category_ID = p.Category_ID
                        WHERE c.Name = N'Dairy' AND s.Customer_ID IS NOT NULL);

-- B3. EXISTS: suppliers that have a pending purchase order
SELECT s.Supplier_ID, s.Name
  FROM dbo.Suppliers AS s
 WHERE EXISTS (SELECT 1 FROM dbo.Purchase_Orders AS po
                WHERE po.Supplier_ID = s.Supplier_ID AND po.Status = N'Pending');

-- B4. NOT EXISTS: employees who never made a sale
SELECT e.Employee_ID, e.Name, e.Role
  FROM dbo.Employees AS e
 WHERE NOT EXISTS (SELECT 1 FROM dbo.Sales AS s WHERE s.Employee_ID = e.Employee_ID);

-- B5. Correlated subquery: each product next to the average price of ITS category
SELECT p.Name, p.Sale_Price,
       (SELECT AVG(p2.Sale_Price) FROM dbo.Products AS p2 WHERE p2.Category_ID = p.Category_ID) AS Category_Avg_Price
  FROM dbo.Products AS p
 ORDER BY p.Category_ID, p.Name;

-- B6. Correlated subquery in WHERE: products that sold more units than the average product
SELECT p.Name,
       (SELECT SUM(sd.Quantity) FROM dbo.Sale_Details AS sd WHERE sd.Product_ID = p.Product_ID) AS Units_Sold
  FROM dbo.Products AS p
 WHERE (SELECT SUM(sd.Quantity) FROM dbo.Sale_Details AS sd WHERE sd.Product_ID = p.Product_ID)
     > (SELECT AVG(Units) FROM (SELECT SUM(Quantity) AS Units FROM dbo.Sale_Details GROUP BY Product_ID) AS t);

-- B7. Derived table (subquery in FROM): best customer by total spending
SELECT TOP (1) c.Name, t.Total_Spent
  FROM (SELECT Customer_ID, SUM(Total_Amount) AS Total_Spent
          FROM dbo.Sales
         WHERE Status = N'Completed' AND Customer_ID IS NOT NULL
         GROUP BY Customer_ID) AS t
  JOIN dbo.Customers AS c ON c.Customer_ID = t.Customer_ID
 ORDER BY t.Total_Spent DESC;

-- B8. ALL: products more expensive than EVERY product in the Snacks category
SELECT Name, Sale_Price
  FROM dbo.Products
 WHERE Sale_Price > ALL (SELECT p.Sale_Price
                           FROM dbo.Products AS p
                           JOIN dbo.Categories AS c ON c.Category_ID = p.Category_ID
                          WHERE c.Name = N'Snacks');

-- B9. Subquery in SELECT: how many products each category has and how many are low on stock
SELECT c.Name AS Category,
       (SELECT COUNT(*) FROM dbo.Products AS p WHERE p.Category_ID = c.Category_ID) AS Products,
       (SELECT COUNT(*) FROM dbo.vw_LowStock AS l WHERE l.Category_Name = c.Name)    AS Low_Stock
  FROM dbo.Categories AS c;
GO

/* =====================================================================
   C. AGGREGATION
   ===================================================================== */

-- C1. GROUP BY + HAVING: categories whose net revenue is above 100
SELECT Category_Name, SUM(Net_Revenue) AS Revenue, SUM(Net_Profit) AS Profit
  FROM dbo.vw_SalesProfit
 GROUP BY Category_Name
HAVING SUM(Net_Revenue) > 100
 ORDER BY Revenue DESC;

-- C2. Sales per employee (who sold how much)
SELECT e.Name AS Employee, COUNT(*) AS Sales_Count, SUM(s.Total_Amount) AS Revenue
  FROM dbo.Sales AS s
  JOIN dbo.Employees AS e ON e.Employee_ID = s.Employee_ID
 WHERE s.Status = N'Completed'
 GROUP BY e.Name
 ORDER BY Revenue DESC;

-- C3. ROLLUP: revenue per category with sub-totals and a grand total
SELECT ISNULL(Category_Name, N'ALL CATEGORIES') AS Category,
       ISNULL(Product_Name,  N'(sub-total)')     AS Product,
       SUM(Net_Revenue) AS Revenue
  FROM dbo.vw_SalesProfit
 GROUP BY ROLLUP (Category_Name, Product_Name);

-- C4. Profit margin per product (CASE expression)
SELECT Product_Name, SUM(Net_Revenue) AS Revenue, SUM(Net_Profit) AS Profit,
       CASE WHEN SUM(Net_Revenue) = 0 THEN 0
            ELSE CAST(100.0 * SUM(Net_Profit) / SUM(Net_Revenue) AS DECIMAL(5,1)) END AS Margin_Percent
  FROM dbo.vw_SalesProfit
 GROUP BY Product_Name
 ORDER BY Margin_Percent DESC;

-- C5. Stock value per category
SELECT Category_Name, SUM(Quantity_In_Stock) AS Units, SUM(Stock_Value) AS Value_At_Cost
  FROM dbo.vw_CurrentStock
 GROUP BY Category_Name
 ORDER BY Value_At_Cost DESC;
GO

/* =====================================================================
   D. CTEs
   ===================================================================== */

-- D1. Simple CTE: products that sold but earn less than 30% margin
WITH Org AS (
    SELECT Employee_ID, Name, Role, Manager_ID,
           0 AS Level,
           CAST(Name AS NVARCHAR(400)) AS Path
      FROM dbo.Employees
     WHERE Manager_ID IS NULL
    UNION ALL
    SELECT e.Employee_ID, e.Name, e.Role, e.Manager_ID,
           o.Level + 1,
           CAST(o.Path + N' > ' + e.Name AS NVARCHAR(400))
      FROM dbo.Employees AS e
      JOIN Org AS o ON e.Manager_ID = o.Employee_ID
)
SELECT REPLICATE(N'    ', Level) + Name AS Employee, Role, Level, Path
  FROM Org
 ORDER BY Path;

-- D2. RECURSIVE CTE: everybody below Ahmed (employee 1) with the sales each one made
WITH Team AS (
    SELECT Employee_ID FROM dbo.Employees WHERE Manager_ID = 1
    UNION ALL
    SELECT e.Employee_ID FROM dbo.Employees AS e JOIN Team AS t ON e.Manager_ID = t.Employee_ID
)
SELECT e.Name, COUNT(s.Sale_ID) AS Sales_Count, ISNULL(SUM(s.Total_Amount), 0) AS Revenue
  FROM Team AS t
  JOIN dbo.Employees AS e ON e.Employee_ID = t.Employee_ID
  LEFT JOIN dbo.Sales AS s ON s.Employee_ID = e.Employee_ID AND s.Status = N'Completed'
 GROUP BY e.Name;
GO


/* =====================================================================
   F. SET OPERATORS
   ===================================================================== */

-- F1. UNION: one contact list for customers and suppliers
SELECT Name, Phone, N'Customer' AS Type FROM dbo.Customers
UNION
SELECT Name, Phone, N'Supplier'         FROM dbo.Suppliers
ORDER BY Type, Name;

-- F2. INTERSECT: products that BOTH Nile Beverages and Delta Foods can supply
SELECT Product_ID FROM dbo.Product_Suppliers WHERE Supplier_ID = 1
INTERSECT
SELECT Product_ID FROM dbo.Product_Suppliers WHERE Supplier_ID = 2;

-- F3. EXCEPT: products that have no supplier linked
SELECT Product_ID FROM dbo.Products
EXCEPT
SELECT Product_ID FROM dbo.Product_Suppliers;
GO

/* =====================================================================
   G. DML WITH JOINS AND SUBQUERIES  (rolled back - the data stays as it was)
      Run as admin: no application user is set, so the audit rows show "(direct DB edit)".
   ===================================================================== */
BEGIN TRANSACTION;

-- G1. UPDATE with JOIN: 10% price increase for the Snacks category
UPDATE p
   SET p.Sale_Price = ROUND(p.Sale_Price * 1.10, 2)
  FROM dbo.Products   AS p
  JOIN dbo.Categories AS c ON c.Category_ID = p.Category_ID
 WHERE c.Name = N'Snacks';

-- G2. UPDATE with subquery: raise the reorder level of products that sold more than 5 units
UPDATE dbo.Inventory
   SET Reorder_Level = Reorder_Level + 5
 WHERE Product_ID IN (SELECT Product_ID FROM dbo.Sale_Details GROUP BY Product_ID HAVING SUM(Quantity) > 5);

-- G3. INSERT ... SELECT: add a new customer for every supplier name (just to show the pattern)
INSERT dbo.Customers (Name, Phone)
SELECT N'Contact of ' + Name, Phone FROM dbo.Suppliers;

-- G4. DELETE with subquery: remove the customers just inserted (customers without any sale)
DELETE FROM dbo.Customers
 WHERE Name LIKE N'Contact of %'
   AND Customer_ID NOT IN (SELECT Customer_ID FROM dbo.Sales WHERE Customer_ID IS NOT NULL);

-- what the audit trigger recorded for these direct edits
SELECT TOP (10) Audit_ID, Table_Name, Record_ID, Action, Changed_By FROM dbo.Audit_Log ORDER BY Audit_ID DESC;

ROLLBACK TRANSACTION;
GO
