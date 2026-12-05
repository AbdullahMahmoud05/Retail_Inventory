"""
Retail & Inventory Management System - desktop application
Tkinter (GUI, light and dark theme) + pyodbc (SQL Server) + pandas (reports) [+ matplotlib for the chart]

Install:   pip install pyodbc pandas matplotlib
Needs:     Microsoft ODBC Driver 17/18 for SQL Server, and the database built with
           Retail_Inventory_DB.sql then Retail_Inventory_DCL.sql.
Run:       python retail_app.py        (demo logins: ahmed / layla = Manager, mona / omar = Staff, password Pass@123)

How it works
  1. The employee types a username and password. The app connects as the low-privilege
     SQL user app_login, which can only read the function fn_Login.
  2. fn_Login returns the employee and his role. The app reconnects as app_manager or
     app_staff (the SQL users from the DCL script) and tells the database who is acting.
  3. Reports are read from views. Every business operation (a sale, a product edit ...)
     is plain INSERT / UPDATE statements inside ONE transaction: all of it is saved, or
     none of it (rollback). Triggers keep Inventory and Audit_Log up to date, and the
     dashboard shows every change a few seconds later.
"""
import re
import warnings
from contextlib import contextmanager
import tkinter as tk
from tkinter import ttk, messagebox
from tkinter import font as tkfont
from datetime import datetime

import numpy as np
import pandas as pd
import pyodbc

try:
    from matplotlib.figure import Figure
    from matplotlib.backends.backend_tkagg import FigureCanvasTkAgg
    HAS_MPL = True
except Exception:                      # the chart is optional
    HAS_MPL = False

warnings.filterwarnings("ignore", category=UserWarning)

# ----------------------------------------------------------------------------- settings
SERVER = r"localhost\SQLEXPRESS"      # أو الاسم اللي بيظهر عندك في SSMS                # e.g. r"localhost\SQLEXPRESS"
DATABASE = "RetailInventoryDB"
DRIVER = "ODBC Driver 17 for SQL Server"      # or "ODBC Driver 18 for SQL Server"
ACCOUNTS = {                           # SQL users created by Retail_Inventory_DCL.sql (change the passwords!)
    "login":   ("app_login",   "ChangeMe#Login1"),
    "Staff":   ("app_staff",   "ChangeMe#Staff1"),
    "Manager": ("app_manager", "ChangeMe#Manager1"),
}
REFRESH_MS = 5000                      # dashboard auto-refresh


# ----------------------------------------------------------------------------- database layer
class Db:
    """One SQL Server connection. Reads run in autocommit; writes use transaction() (commit or rollback)."""

    def __init__(self, kind):
        user, pwd = ACCOUNTS[kind]
        self.conn = pyodbc.connect(
            f"DRIVER={{{DRIVER}}};SERVER={SERVER};DATABASE={DATABASE};"
            f"UID={user};PWD={pwd};TrustServerCertificate=yes",
            autocommit=True,
        )

    def set_actor(self, employee_id):
        """Tell the database who is acting: the audit triggers read it to fill Audit_Log.Changed_By."""
        self.conn.cursor().execute(
            f"EXEC sys.sp_set_session_context @key = N'Actor_ID', @value = {int(employee_id)}")

    def query(self, sql, params=()):
        """Run a SELECT -> pandas DataFrame."""
        cur = self.conn.cursor()
        cur.execute(sql, params)
        cols = [c[0] for c in cur.description] if cur.description else []
        rows = [tuple(r) for r in cur.fetchall()] if cols else []
        return pd.DataFrame(rows, columns=cols)

    @contextmanager
    def transaction(self):
        """BEGIN ... COMMIT. Any error inside the block rolls everything back."""
        self.conn.autocommit = False
        cur = self.conn.cursor()
        try:
            yield cur
            self.conn.commit()
        except Exception:
            self.conn.rollback()
            raise
        finally:
            self.conn.autocommit = True

    def close(self):
        try:
            self.conn.close()
        except Exception:
            pass


FRIENDLY = {                                   # constraint / trigger name -> message for the user
    "CK_Inventory_Qty": "Not enough stock for one of the products.",
    "UQ_Products_Name": "A product with this name already exists.",
    "CK_Products_Cost": "Prices cannot be negative.",
    "CK_Products_Price": "Prices cannot be negative.",
    "CK_Inventory_Reorder": "The reorder level cannot be negative.",
    "UQ_Employees_Email": "This email is already used by another employee.",
    "CK_Employees_Email": "The email address is not valid.",
    "CK_Employees_Phone": "A phone number is required.",
    "UQ_Employees_Username": "This username is already taken.",
    "CK_Employees_NotSelf": "An employee cannot be his own manager.",
}


def clean_error(err):
    """Turn the long ODBC error text into a short message a user can understand."""
    msg = str(err.args[1]) if len(err.args) > 1 else str(err)
    for name, text in FRIENDLY.items():
        if name in msg:
            return text
    if "permission was denied" in msg.lower():
        return "You do not have permission to do this."
    msg = re.sub(r"\[[^\]]*\]", "", msg)                  # [ODBC Driver ...][SQL Server]
    msg = re.sub(r"\(\d+\)\s*\(SQLExec\w*\)", "", msg)
    msg = re.sub(r"\(SQLExec\w*\)", "", msg)
    return msg.strip(" ;.\n") or "Database error"


# ----------------------------------------------------------------------------- look & feel
# One accent colour, quiet surfaces. Richness lives in the content (numbers, chart, feed), not in the chrome.
THEMES = {
    "light": dict(bg="#F6F4EF", surface="#FFFFFF", side="#EDEAE1", side_hover="#E3DFD3", ink="#1D2327",
                  muted="#667075", line="#E2DED3", accent="#0F6B5C", accent_hover="#0B5549", accent_ink="#FFFFFF",
                  select="#DCEBE6", warn="#B45309", tint_new="#FFF0BD", tint_mine="#E4F1EC", chart2="#B9B3A4"),
    "dark":  dict(bg="#121618", surface="#1A1F22", side="#0E1112", side_hover="#171C1E", ink="#E7E9E4",
                  muted="#8B9498", line="#2A3236", accent="#45BFA5", accent_hover="#5ACDB5", accent_ink="#07201A",
                  select="#233B35", warn="#E0A24A", tint_new="#3A3218", tint_mine="#1F3732", chart2="#5C666A"),
}
T = dict(THEMES["light"])              # the colours in use (changed in place by apply_theme)
FONT = "TkDefaultFont"


def F(size=10, weight="normal"):
    return (FONT, size, weight)


def pick_font():
    global FONT
    have = set(tkfont.families())
    for name in ("Inter", "Segoe UI", "SF Pro Text", "Helvetica Neue", "Noto Sans", "DejaVu Sans"):
        if name in have:
            FONT = name
            return
    FONT = tkfont.nametofont("TkDefaultFont").actual("family")


def apply_theme(root, name):
    """(Re)configure every ttk style. Widgets pick the new colours up immediately."""
    T.clear()
    T.update(THEMES[name])
    s = ttk.Style(root)
    s.theme_use("clam")
    root.configure(background=T["bg"])
    s.configure(".", background=T["bg"], foreground=T["ink"], font=F(10), bordercolor=T["line"],
                lightcolor=T["line"], darkcolor=T["line"], troughcolor=T["bg"], focuscolor=T["bg"])

    # three surfaces: page, card, sidebar (and the accent panel on the login screen)
    for prefix, bg in (("", T["bg"]), ("Card.", T["surface"]), ("Side.", T["side"]), ("Hero.", T["accent"])):
        fg = T["accent_ink"] if prefix == "Hero." else T["ink"]
        mu = T["accent_ink"] if prefix == "Hero." else T["muted"]
        s.configure(f"{prefix}TFrame", background=bg)
        s.configure(f"{prefix}TLabel", background=bg, foreground=fg, font=F(10))
        s.configure(f"{prefix}Muted.TLabel", background=bg, foreground=mu, font=F(10))
        s.configure(f"{prefix}Eyebrow.TLabel", background=bg, foreground=mu, font=F(8, "bold"))
    s.configure("Line.TFrame", background=T["line"])
    s.configure("H1.TLabel", font=F(20, "bold"))
    s.configure("Toast.TLabel", foreground=T["accent"], font=F(10, "bold"))
    # (a style like "Card.Big.TLabel" does NOT inherit from "Card.TLabel", so colours are repeated on purpose)
    s.configure("Card.Big.TLabel", background=T["surface"], foreground=T["ink"], font=F(18, "bold"))
    s.configure("Card.Total.TLabel", background=T["surface"], foreground=T["ink"], font=F(24, "bold"))
    s.configure("Card.Hero.TLabel", background=T["surface"], foreground=T["accent"], font=F(38, "bold"))
    s.configure("Side.Brand.TLabel", background=T["side"], foreground=T["ink"], font=F(13, "bold"))
    s.configure("Hero.Big.TLabel", background=T["accent"], foreground=T["accent_ink"], font=F(28, "bold"))

    # buttons
    s.configure("TButton", background=T["surface"], foreground=T["ink"], bordercolor=T["line"], lightcolor=T["surface"],
                darkcolor=T["surface"], focusthickness=0, focuscolor=T["surface"], padding=(14, 8), relief="flat", font=F(10))
    s.map("TButton", background=[("active", T["bg"])], bordercolor=[("active", T["muted"])])
    s.configure("Primary.TButton", background=T["accent"], foreground=T["accent_ink"], bordercolor=T["accent"],
                lightcolor=T["accent"], darkcolor=T["accent"], font=F(10, "bold"))
    s.map("Primary.TButton", background=[("disabled", T["line"]), ("active", T["accent_hover"])],
          foreground=[("disabled", T["muted"])], bordercolor=[("disabled", T["line"]), ("active", T["accent_hover"])])
    s.configure("Ghost.TButton", background=T["surface"], foreground=T["muted"], borderwidth=0, padding=(10, 6))
    s.map("Ghost.TButton", foreground=[("active", T["ink"])], background=[("active", T["surface"])])
    s.configure("Link.TButton", background=T["bg"], foreground=T["muted"], borderwidth=0, padding=(10, 6))
    s.map("Link.TButton", foreground=[("active", T["ink"])], background=[("active", T["bg"])])
    s.configure("Nav.TButton", background=T["side"], foreground=T["muted"], borderwidth=0, anchor="w",
                padding=(18, 11), font=F(10))
    s.map("Nav.TButton", background=[("active", T["side_hover"])], foreground=[("active", T["ink"])])
    s.configure("NavOn.TButton", background=T["surface"], foreground=T["accent"], borderwidth=0, anchor="w",
                padding=(18, 11), font=F(10, "bold"))
    s.map("NavOn.TButton", background=[("active", T["surface"])])

    # inputs
    for name_ in ("TEntry", "TCombobox", "TSpinbox"):
        s.configure(name_, fieldbackground=T["surface"], foreground=T["ink"], bordercolor=T["line"],
                    lightcolor=T["line"], darkcolor=T["line"], insertcolor=T["ink"], padding=(8, 6),
                    arrowcolor=T["muted"], background=T["surface"], selectbackground=T["select"], selectforeground=T["ink"])
        s.map(name_, bordercolor=[("focus", T["accent"])], lightcolor=[("focus", T["accent"])],
              darkcolor=[("focus", T["accent"])], fieldbackground=[("readonly", T["surface"])],
              foreground=[("readonly", T["ink"])])
    root.option_add("*TCombobox*Listbox.background", T["surface"])
    root.option_add("*TCombobox*Listbox.foreground", T["ink"])
    root.option_add("*TCombobox*Listbox.selectBackground", T["select"])
    root.option_add("*TCombobox*Listbox.selectForeground", T["ink"])
    root.option_add("*TCombobox*Listbox.font", F(10))
    s.configure("Card.TCheckbutton", background=T["surface"], foreground=T["ink"], focuscolor=T["surface"], font=F(10),
                indicatorbackground=T["surface"], indicatorforeground=T["accent_ink"],
                upperbordercolor=T["muted"], lowerbordercolor=T["muted"])
    s.map("Card.TCheckbutton", background=[("active", T["surface"])],
          indicatorbackground=[("selected", T["accent"]), ("!selected", T["surface"])])

    # tables
    def fixed_map(option):             # works around a Tk 8.6.9 bug where tags lose their colours
        return [e for e in s.map("Treeview", query_opt=option) if e[:2] != ("!disabled", "!selected") and e[:-1] != ("selected",)]
    s.configure("Treeview", background=T["surface"], fieldbackground=T["surface"], foreground=T["ink"],
                rowheight=32, borderwidth=0, font=F(10))
    s.layout("Treeview", [("Treeview.treearea", {"sticky": "nswe"})])
    s.map("Treeview", background=[("selected", T["select"])] + fixed_map("background"),
          foreground=[("selected", T["ink"])] + fixed_map("foreground"))
    s.configure("Treeview.Heading", background=T["surface"], foreground=T["muted"], font=F(8, "bold"),
                relief="flat", borderwidth=0, padding=(8, 8))
    s.map("Treeview.Heading", background=[("active", T["surface"])])
    s.configure("Vertical.TScrollbar", background=T["line"], troughcolor=T["surface"], bordercolor=T["surface"],
                lightcolor=T["line"], darkcolor=T["line"], relief="flat", gripcount=0)
    s.layout("Vertical.TScrollbar", [("Vertical.Scrollbar.trough", {"sticky": "ns", "children": [
        ("Vertical.Scrollbar.thumb", {"expand": "1", "sticky": "nswe"})]})])


# ----------------------------------------------------------------------------- small GUI helpers
HEAD = {"Product_ID": "ID", "Product_Name": "Product", "Category_Name": "Category", "Sale_Price": "Price",
        "Cost_Price": "Cost", "Quantity_In_Stock": "In stock", "Reorder_Level": "Reorder at", "Is_Active": "Active",
        "Employee_ID": "ID", "Employee_Name": "Name", "Manager_Name": "Manager", "Sales_Count": "Sales",
        "By_Employee": "By", "Event_Time": "Time", "Line_Total": "Total"}
NUMERIC = {"Sale_Price", "Cost_Price", "Quantity_In_Stock", "Reorder_Level", "Shortage", "Sales_Count",
           "Revenue", "Profit", "Qty", "Price", "Line_Total"}


def money(v):
    try:
        return f"{float(v):,.2f}"
    except Exception:
        return str(v)


def card(parent, pad=(18, 16)):
    """A flat panel with a hairline border. Returns (outer, inner): grid/pack the outer, put content in the inner."""
    outer = ttk.Frame(parent, style="Line.TFrame", padding=1)
    inner = ttk.Frame(outer, style="Card.TFrame", padding=pad)
    inner.pack(fill="both", expand=True)
    return outer, inner


def eyebrow(parent, text):
    return ttk.Label(parent, text=text.upper(), style="Card.Eyebrow.TLabel")


def divider(parent, pady=12):
    ttk.Frame(parent, style="Line.TFrame", height=1).pack(fill="x", pady=pady)


def make_tree(parent, columns, widths, height=8, display=None):
    frame = ttk.Frame(parent, style="Card.TFrame")
    tree = ttk.Treeview(frame, columns=columns, show="headings", height=height, selectmode="browse")
    if display:
        tree["displaycolumns"] = display
    for col, width in zip(columns, widths):
        right = col in NUMERIC
        tree.heading(col, text=HEAD.get(col, col.replace("_", " ")).upper(), anchor="e" if right else "w")
        tree.column(col, width=width, minwidth=40, anchor="e" if right else "w")
    bar = ttk.Scrollbar(frame, orient="vertical", command=tree.yview)
    tree.configure(yscrollcommand=bar.set)
    tree.pack(side="left", fill="both", expand=True)
    bar.pack(side="right", fill="y")
    return frame, tree


def fill_tree(tree, df, money_cols=(), tag_fn=None):
    tree.delete(*tree.get_children())
    cols = tree["columns"]
    for rec in df.to_dict("records"):
        vals = []
        for c in cols:
            v = rec.get(c, "")
            if v is None or (isinstance(v, float) and pd.isna(v)):
                v = ""
            elif isinstance(v, (bool, np.bool_)):
                v = "Yes" if v else "No"
            elif c in money_cols:
                v = money(v)
            vals.append(v)
        tree.insert("", "end", values=vals, tags=((tag_fn(rec),) if tag_fn else ()))


def selected_values(tree):
    sel = tree.selection()
    return tree.item(sel[0], "values") if sel else None


def form_field(parent, label, widget_factory):
    """A label above an input, stacked. Returns the input."""
    ttk.Label(parent, text=label, style="Card.Muted.TLabel").pack(anchor="w", pady=(12, 3))
    w = widget_factory(parent)
    w.pack(fill="x")
    return w


class Page(ttk.Frame):
    title = ""

    def __init__(self, parent, app):
        super().__init__(parent)
        self.app = app

    def refresh(self):
        pass

    def restyle(self):                 # called after the light/dark switch
        pass


# ----------------------------------------------------------------------------- dashboard
class DashboardTab(Page):
    title = "Dashboard"
    HERO = ("Today_Revenue", "Today_Profit", "Today_Sales")
    KPIS = [("Today's revenue", "Today_Revenue", True), ("Today's profit", "Today_Profit", True),
            ("Sales today", "Today_Sales", False), ("Month revenue", "Month_Revenue", True),
            ("Low-stock items", "Low_Stock_Items", False), ("Pending orders", "Pending_Orders", False),
            ("Stock value", "Stock_Value", True), ("Changes (24 h)", "Changes_Last_24h", False)]

    def __init__(self, parent, app):
        super().__init__(parent, app)
        self.seen = set()              # activity rows already shown (to highlight the new ones)
        self.first_load = True
        self.last_kpi = None
        self.months = None
        self.columnconfigure(0, weight=1)
        self.rowconfigure(1, weight=1, minsize=220)
        self.rowconfigure(2, weight=1, minsize=200)

        # --- the numbers: one big moment (today's revenue) and a quiet strip under it
        outer, top = card(self, pad=(26, 22))
        outer.grid(row=0, column=0, sticky="ew")
        self.kpi_labels = {}
        head = ttk.Frame(top, style="Card.TFrame")
        head.pack(fill="x")
        head.columnconfigure(0, weight=1)
        titles = {k: t for t, k, _ in self.KPIS}
        for col, key in enumerate(self.HERO):
            box = ttk.Frame(head, style="Card.TFrame")
            box.grid(row=0, column=col, sticky="w", padx=(0, 48) if col else 0)
            eyebrow(box, titles[key]).pack(anchor="w")
            lbl = ttk.Label(box, text="-", style="Card.Hero.TLabel" if col == 0 else "Card.Big.TLabel")
            lbl.pack(anchor="w", pady=(6 if col == 0 else 14, 0))
            self.kpi_labels[key] = lbl
        head.columnconfigure(0, weight=1)
        divider(top, pady=18)
        strip = ttk.Frame(top, style="Card.TFrame")
        strip.pack(fill="x")
        rest = [k for k in self.KPIS if k[1] not in self.HERO]
        for col, (title, key, _) in enumerate(rest):
            strip.columnconfigure(col, weight=1, uniform="kpi")
            box = ttk.Frame(strip, style="Card.TFrame")
            box.grid(row=0, column=col, sticky="w")
            eyebrow(box, title).pack(anchor="w")
            lbl = ttk.Label(box, text="-", style="Card.Big.TLabel")
            lbl.pack(anchor="w", pady=(4, 0))
            self.kpi_labels[key] = lbl

        # --- chart and low stock
        mid = ttk.Frame(self)
        mid.grid(row=1, column=0, sticky="nsew", pady=14)
        mid.rowconfigure(0, weight=1)
        mid.columnconfigure(0, weight=3, uniform="mid")
        mid.columnconfigure(1, weight=2, uniform="mid")
        o1, left = card(mid)
        o1.grid(row=0, column=0, sticky="nsew", padx=(0, 12))
        eyebrow(left, "Monthly sales").pack(anchor="w", pady=(0, 6))
        if HAS_MPL:
            self.fig = Figure(figsize=(5.2, 2.4), dpi=100)
            self.ax = self.fig.add_subplot(111)
            self.canvas = FigureCanvasTkAgg(self.fig, master=left)
            self.canvas.get_tk_widget().configure(highlightthickness=0)
            self.canvas.get_tk_widget().pack(fill="both", expand=True)
        else:
            f, self.month_tree = make_tree(left, ("Month", "Sales_Count", "Revenue", "Profit"), (90, 80, 100, 100), 6)
            f.pack(fill="both", expand=True)
        o2, right = card(mid)
        o2.grid(row=0, column=1, sticky="nsew")
        eyebrow(right, "Low stock - at or below reorder level").pack(anchor="w", pady=(0, 6))
        f, self.low_tree = make_tree(right, ("Product_Name", "Quantity_In_Stock", "Reorder_Level", "Shortage"),
                                     (170, 80, 90, 70), 5)
        f.pack(fill="both", expand=True)

        # --- live feed of what changed in the database
        o3, bottom = card(self)
        o3.grid(row=2, column=0, sticky="nsew")
        row = ttk.Frame(bottom, style="Card.TFrame")
        row.pack(fill="x", pady=(0, 6))
        eyebrow(row, "Recent changes in the database").pack(side="left")
        ttk.Label(row, text="newest first - new rows are highlighted", style="Card.Muted.TLabel").pack(side="right")
        f, self.act_tree = make_tree(bottom, ("Event_Time", "Source", "Action", "Details", "By_Employee"),
                                     (150, 90, 140, 520, 130), 6)
        f.pack(fill="both", expand=True)
        self.restyle()

    def restyle(self):
        self.act_tree.tag_configure("new", background=T["tint_new"])
        self.low_tree.tag_configure("low", foreground=T["warn"])
        self.render_kpis()
        self.draw_chart()

    def render_kpis(self):
        if self.last_kpi is None:
            return
        for title, key, is_money in self.KPIS:
            lbl = self.kpi_labels[key]
            val = self.last_kpi[key]
            lbl.config(text=money(val) if is_money else str(int(val)))
            lbl.config(foreground=T["warn"] if key == "Low_Stock_Items" and int(val) > 0 else
                       (T["accent"] if key == "Today_Revenue" else T["ink"]))

    def draw_chart(self):
        if not HAS_MPL:
            return
        months, ax = self.months, self.ax
        ax.clear()
        ax.set_axis_on()
        self.fig.set_facecolor(T["surface"])
        ax.set_facecolor(T["surface"])
        if months is None or months.empty:
            ax.set_axis_off()
            ax.text(0.5, 0.5, "No sales yet", ha="center", va="center", color=T["muted"], transform=ax.transAxes)
        else:
            labels = pd.to_datetime(months["Month_Start"]).dt.strftime("%b %Y")
            x = np.arange(len(months))
            ax.bar(x - 0.2, months["Revenue"].astype(float), 0.38, label="Revenue", color=T["accent"])
            ax.bar(x + 0.2, months["Profit"].astype(float), 0.38, label="Profit", color=T["chart2"])
            ax.set_xticks(x)
            ax.set_xticklabels(labels, fontsize=8)
            ax.yaxis.set_major_formatter(lambda v, _p: f"{v:,.0f}")
            ax.tick_params(colors=T["muted"], labelsize=8, length=0)
            ax.grid(axis="y", color=T["line"], linewidth=0.8)
            ax.set_axisbelow(True)
            for side in ("top", "right", "left"):
                ax.spines[side].set_visible(False)
            ax.spines["bottom"].set_color(T["line"])
            ax.legend(fontsize=8, frameon=False, labelcolor=T["muted"], loc="upper left")
        self.fig.tight_layout(pad=1.0)
        self.canvas.get_tk_widget().configure(background=T["surface"])
        self.canvas.draw_idle()

    def refresh(self):
        db = self.app.db
        try:
            k = db.query("SELECT * FROM dbo.vw_DashboardKPIs")
            if not k.empty:
                self.last_kpi = k.iloc[0]
                self.render_kpis()

            self.months = db.query("SELECT Month_Start, Sales_Count, Revenue, Profit FROM dbo.vw_MonthlySales ORDER BY Month_Start")
            if HAS_MPL:
                self.draw_chart()
            else:
                m = self.months
                m = m.assign(Month=pd.to_datetime(m["Month_Start"]).dt.strftime("%b %Y")) if not m.empty else m
                fill_tree(self.month_tree, m, money_cols=("Revenue", "Profit"))

            fill_tree(self.low_tree, db.query(
                "SELECT Product_Name, Quantity_In_Stock, Reorder_Level, Shortage FROM dbo.vw_LowStock ORDER BY Shortage DESC"),
                tag_fn=lambda r: "low")

            act = db.query("SELECT TOP (40) Event_Time, Source, Action, Details, By_Employee "
                           "FROM dbo.vw_RecentActivity ORDER BY Event_Time DESC")
            keys = {(str(r["Event_Time"]), r["Action"], r["Details"]) for r in act.to_dict("records")}
            new_keys = set() if self.first_load else keys - self.seen
            fill_tree(self.act_tree, act,
                      tag_fn=lambda r: "new" if (str(r["Event_Time"]), r["Action"], r["Details"]) in new_keys else "")
            self.seen |= keys
            self.first_load = False
            self.app.set_status(f"Updated {datetime.now():%H:%M:%S}  -  auto every {REFRESH_MS // 1000} s")
        except pyodbc.Error as e:
            self.app.set_status("Refresh failed: " + clean_error(e))


# ----------------------------------------------------------------------------- sales (point of sale)
class SalesTab(Page):
    title = "Sales"

    def __init__(self, parent, app):
        super().__init__(parent, app)
        self.cart = {}                 # product_id -> {"name", "price", "qty"}
        self.customers = {"Walk-in customer": None}
        self.products = pd.DataFrame()
        self.columnconfigure(0, weight=3, uniform="pos")
        self.columnconfigure(1, weight=2, uniform="pos")
        self.rowconfigure(0, weight=1)

        # --- left: pick products
        o1, left = card(self)
        o1.grid(row=0, column=0, sticky="nsew", padx=(0, 14))
        bar = ttk.Frame(left, style="Card.TFrame")
        bar.pack(fill="x", pady=(0, 8))
        eyebrow(bar, "Products").pack(side="left")
        self.q = tk.StringVar()
        self.q.trace_add("write", lambda *_: self.draw_products())
        ttk.Entry(bar, textvariable=self.q, width=26).pack(side="right")
        ttk.Label(bar, text="Search", style="Card.Muted.TLabel").pack(side="right", padx=8)
        f, self.ptree = make_tree(left, ("Product_ID", "Product_Name", "Category_Name", "Sale_Price", "Quantity_In_Stock"),
                                  (60, 220, 130, 90, 90), 16)
        f.pack(fill="both", expand=True)
        divider(left, pady=10)
        row = ttk.Frame(left, style="Card.TFrame")
        row.pack(fill="x")
        ttk.Label(row, text="Quantity", style="Card.Muted.TLabel").pack(side="left")
        self.qty = tk.IntVar(value=1)
        ttk.Spinbox(row, from_=1, to=999, textvariable=self.qty, width=6).pack(side="left", padx=10)
        ttk.Button(row, text="Add to cart", style="Primary.TButton", command=self.add).pack(side="left")
        self.ptree.bind("<Double-1>", lambda _e: self.add())

        # --- right: the cart
        o2, right = card(self)
        o2.grid(row=0, column=1, sticky="nsew")
        top = ttk.Frame(right, style="Card.TFrame")
        top.pack(fill="x", pady=(0, 8))
        eyebrow(top, "Cart").pack(side="left")
        ttk.Button(top, text="Clear", style="Ghost.TButton", command=self.clear).pack(side="right")
        ttk.Button(top, text="Remove selected", style="Ghost.TButton", command=self.remove).pack(side="right")
        f, self.ctree = make_tree(right, ("Product_ID", "Product", "Qty", "Price", "Line_Total"), (50, 190, 50, 80, 90), 10,
                                  display=("Product", "Qty", "Price", "Line_Total"))
        f.pack(fill="both", expand=True)
        divider(right, pady=10)
        ttk.Label(right, text="Customer", style="Card.Muted.TLabel").pack(anchor="w")
        self.cust_var = tk.StringVar(value="Walk-in customer")
        self.cust_box = ttk.Combobox(right, textvariable=self.cust_var, state="readonly", width=30)
        self.cust_box.pack(fill="x", pady=(3, 12))
        trow = ttk.Frame(right, style="Card.TFrame")
        trow.pack(fill="x", pady=(0, 12))
        ttk.Label(trow, text="TOTAL", style="Card.Eyebrow.TLabel").pack(side="left", anchor="s", pady=(0, 6))
        self.total_lbl = ttk.Label(trow, text="0.00", style="Card.Total.TLabel")
        self.total_lbl.pack(side="right")
        ttk.Button(right, text="Complete sale", style="Primary.TButton", command=self.checkout).pack(fill="x")
        ttk.Label(right, text="Saved as one database transaction: all of it or none of it.",
                  style="Card.Muted.TLabel", wraplength=300).pack(anchor="w", pady=(8, 0))
        self.restyle()

    def restyle(self):
        self.ptree.tag_configure("out", foreground=T["muted"])

    def refresh(self):
        try:
            self.products = self.app.db.query(
                "SELECT Product_ID, Product_Name, Category_Name, Sale_Price, Quantity_In_Stock "
                "FROM dbo.vw_ProductCatalog WHERE Is_Active = 1 ORDER BY Product_Name")
            self.draw_products()
            cust = self.app.db.query("SELECT Customer_ID, Name FROM dbo.vw_CustomerList ORDER BY Name")
            self.customers = {"Walk-in customer": None}
            for r in cust.to_dict("records"):
                self.customers[f"{r['Customer_ID']} - {r['Name']}"] = int(r["Customer_ID"])
            self.cust_box["values"] = list(self.customers)
            if self.cust_var.get() not in self.customers:
                self.cust_var.set("Walk-in customer")
        except pyodbc.Error as e:
            messagebox.showerror("Database", clean_error(e))

    def draw_products(self):
        df, q = self.products, self.q.get().strip().lower()
        if q and not df.empty:
            name = df["Product_Name"].fillna("").astype(str).str.lower().str.contains(q, regex=False)
            cat = df["Category_Name"].fillna("").astype(str).str.lower().str.contains(q, regex=False)
            df = df[name | cat]
        fill_tree(self.ptree, df, money_cols=("Sale_Price",),
                  tag_fn=lambda r: "out" if int(r["Quantity_In_Stock"]) <= 0 else "")

    def add(self):
        vals = selected_values(self.ptree)
        if not vals:
            messagebox.showinfo("Cart", "Select a product first.")
            return
        try:
            qty = int(self.qty.get())
        except (tk.TclError, ValueError):
            messagebox.showwarning("Cart", "Quantity must be a whole number.")
            return
        if qty <= 0:
            messagebox.showwarning("Cart", "Quantity must be greater than zero.")
            return
        pid, name, price, stock = int(vals[0]), vals[1], float(str(vals[3]).replace(",", "")), int(vals[4])
        have = self.cart.get(pid, {"qty": 0})["qty"]
        if have + qty > stock:
            messagebox.showwarning("Cart", f"Only {stock} in stock for {name}.")
            return
        self.cart[pid] = {"name": name, "price": price, "qty": have + qty}
        self.draw_cart()

    def remove(self):
        vals = selected_values(self.ctree)
        if vals:
            self.cart.pop(int(vals[0]), None)
            self.draw_cart()

    def clear(self):
        self.cart.clear()
        self.draw_cart()

    def draw_cart(self):
        self.ctree.delete(*self.ctree.get_children())
        total = 0.0
        for pid, it in self.cart.items():
            line = it["qty"] * it["price"]
            total += line
            self.ctree.insert("", "end", values=(pid, it["name"], it["qty"], money(it["price"]), money(line)))
        self.total_lbl.config(text=money(total))

    def checkout(self):
        if not self.cart:
            messagebox.showinfo("Checkout", "The cart is empty.")
            return
        customer = self.customers.get(self.cust_var.get())
        emp = self.app.user["id"]
        try:
            with self.app.db.transaction() as cur:              # one transaction: all of it or none of it
                cur.execute("SET NOCOUNT ON; INSERT dbo.Sales (Customer_ID, Employee_ID) VALUES (?, ?); "
                            "SELECT CAST(SCOPE_IDENTITY() AS INT);", (customer, emp))
                sale_id = cur.fetchone()[0]
                for pid, it in self.cart.items():
                    # price and cost are copied from the product at this moment
                    cur.execute("INSERT dbo.Sale_Details (Sale_ID, Product_ID, Quantity, Unit_Price, Unit_Cost) "
                                "SELECT ?, Product_ID, ?, Sale_Price, Cost_Price FROM dbo.Products "
                                "WHERE Product_ID = ? AND Is_Active = 1", (sale_id, it["qty"], pid))
                    if cur.rowcount != 1:
                        raise ValueError(f'"{it["name"]}" is not available.')
                    # ledger row: the trigger lowers Inventory (and refuses if stock would go negative)
                    cur.execute("INSERT dbo.Stock_Movements (Product_ID, Movement_Type, Quantity_Change, Employee_ID, Sale_ID) "
                                "VALUES (?, 'SALE_OUT', ?, ?, ?)", (pid, -it["qty"], emp, sale_id))
                cur.execute("UPDATE dbo.Sales SET Total_Amount = (SELECT SUM(Quantity * Unit_Price) "
                            "FROM dbo.Sale_Details WHERE Sale_ID = ?) WHERE Sale_ID = ?", (sale_id, sale_id))
        except pyodbc.Error as e:
            messagebox.showerror("Sale rejected", clean_error(e))      # e.g. "Not enough stock ..."
            return
        except ValueError as e:
            messagebox.showerror("Sale rejected", str(e))
            return
        self.cart.clear()
        self.draw_cart()
        self.app.refresh_all()
        self.app.toast(f"Sale #{sale_id} saved - stock updated")


# ----------------------------------------------------------------------------- products (view for staff, edit for managers)
class ProductsTab(Page):
    title = "Products"

    def __init__(self, parent, app):
        super().__init__(parent, app)
        self.is_manager = app.user["role"] == "Manager"
        self.columnconfigure(0, weight=1)
        self.rowconfigure(0, weight=1)
        if self.is_manager:
            cols = ("Product_ID", "Product_Name", "Category_Name", "Cost_Price", "Sale_Price",
                    "Quantity_In_Stock", "Reorder_Level", "Is_Active")
            widths = (60, 210, 120, 80, 80, 90, 90, 60)
        else:
            cols = ("Product_ID", "Product_Name", "Category_Name", "Sale_Price", "Quantity_In_Stock", "Is_Active")
            widths = (60, 240, 140, 90, 100, 70)
        outer, body = card(self, pad=(14, 12))
        outer.grid(row=0, column=0, sticky="nsew", padx=(0, 14) if self.is_manager else 0)
        f, self.tree = make_tree(body, cols, widths, 14)
        f.pack(fill="both", expand=True)
        if not self.is_manager:
            ttk.Label(body, text="View only - product data can be changed by a manager.",
                      style="Card.Muted.TLabel").pack(anchor="w", pady=(10, 0))
            return
        self.tree.bind("<<TreeviewSelect>>", self.on_select)

        o2, box = card(self, pad=(20, 18))
        o2.grid(row=0, column=1, sticky="ns")
        eyebrow(box, "Edit product").pack(anchor="w")
        self.hint = ttk.Label(box, text="Select a product in the table.", style="Card.Muted.TLabel")
        self.hint.pack(anchor="w", pady=(4, 0))
        self.vars = {k: tk.StringVar() for k in ("name", "sale", "cost", "reorder")}
        self.active = tk.BooleanVar(value=True)
        for label, key in (("Name", "name"), ("Sale price", "sale"), ("Cost price", "cost"), ("Reorder level", "reorder")):
            form_field(box, label, lambda p, k=key: ttk.Entry(p, textvariable=self.vars[k], width=28))
        ttk.Checkbutton(box, text="Active (can be sold)", variable=self.active,
                        style="Card.TCheckbutton").pack(anchor="w", pady=(14, 0))
        ttk.Button(box, text="Save changes", style="Primary.TButton", command=self.save).pack(fill="x", pady=(18, 0))

    def refresh(self):
        try:
            if self.is_manager:
                df = self.app.db.query(
                    "SELECT Product_ID, Product_Name, Category_Name, Cost_Price, Sale_Price, Quantity_In_Stock, "
                    "Reorder_Level, Is_Active FROM dbo.vw_CurrentStock ORDER BY Product_ID")
                fill_tree(self.tree, df, money_cols=("Cost_Price", "Sale_Price"))
            else:
                df = self.app.db.query(
                    "SELECT Product_ID, Product_Name, Category_Name, Sale_Price, Quantity_In_Stock, Is_Active "
                    "FROM dbo.vw_ProductCatalog ORDER BY Product_ID")
                fill_tree(self.tree, df, money_cols=("Sale_Price",))
        except pyodbc.Error as e:
            messagebox.showerror("Database", clean_error(e))

    def on_select(self, _event=None):
        if not self.is_manager:
            return
        v = selected_values(self.tree)
        if v:
            self.vars["name"].set(v[1])
            self.vars["cost"].set(str(v[3]).replace(",", ""))
            self.vars["sale"].set(str(v[4]).replace(",", ""))
            self.vars["reorder"].set(v[6])
            self.active.set(v[7] == "Yes")
            self.hint.config(text=f"Product #{v[0]}")

    def save(self):
        v = selected_values(self.tree)
        if not v:
            messagebox.showinfo("Product", "Select a product first.")
            return
        pid = int(v[0])
        try:
            sale = float(self.vars["sale"].get())
            cost = float(self.vars["cost"].get())
            reorder = int(self.vars["reorder"].get())
        except ValueError:
            messagebox.showwarning("Product", "Prices must be numbers and the reorder level a whole number.")
            return
        name = self.vars["name"].get().strip()
        if not name:
            messagebox.showwarning("Product", "The product name is required.")
            return
        try:
            with self.app.db.transaction() as cur:              # triggers write the change to Audit_Log
                cur.execute("UPDATE dbo.Products SET Name = ?, Cost_Price = ?, Sale_Price = ?, Is_Active = ? "
                            "WHERE Product_ID = ?", (name, cost, sale, 1 if self.active.get() else 0, pid))
                cur.execute("UPDATE dbo.Inventory SET Reorder_Level = ? WHERE Product_ID = ?", (reorder, pid))
        except pyodbc.Error as e:
            messagebox.showerror("Not saved", clean_error(e))
            return
        self.app.refresh_all()
        self.app.toast("Product saved - it is already in the activity feed")


# ----------------------------------------------------------------------------- team (managers only)
class TeamTab(Page):
    title = "Team"

    def __init__(self, parent, app):
        super().__init__(parent, app)
        self.columnconfigure(0, weight=1)
        self.rowconfigure(0, weight=1)
        cols = ("Employee_ID", "Employee_Name", "Role", "Manager_Name", "Phone", "Email", "Is_Active", "Sales_Count", "Revenue")
        outer, body = card(self, pad=(14, 12))
        outer.grid(row=0, column=0, sticky="nsew", padx=(0, 14))
        f, self.tree = make_tree(body, cols, (60, 150, 80, 140, 110, 210, 60, 60, 90), 12)
        f.pack(fill="both", expand=True)
        self.tree.bind("<<TreeviewSelect>>", self.on_select)
        ttk.Label(body, text="Highlighted rows report directly to you - only those can be edited "
                             "(the database refuses any other change).", style="Card.Muted.TLabel").pack(anchor="w", pady=(10, 0))

        o2, box = card(self, pad=(20, 18))
        o2.grid(row=0, column=1, sticky="ns")
        eyebrow(box, "Edit employee").pack(anchor="w")
        self.hint = ttk.Label(box, text="Select an employee in the table.", style="Card.Muted.TLabel")
        self.hint.pack(anchor="w", pady=(4, 0))
        self.name, self.phone, self.email = tk.StringVar(), tk.StringVar(), tk.StringVar()
        self.role, self.manager = tk.StringVar(), tk.StringVar()
        self.active = tk.BooleanVar(value=True)
        form_field(box, "Name", lambda p: ttk.Entry(p, textvariable=self.name, width=30))
        form_field(box, "Phone", lambda p: ttk.Entry(p, textvariable=self.phone, width=30))
        form_field(box, "Email", lambda p: ttk.Entry(p, textvariable=self.email, width=30))
        form_field(box, "Role", lambda p: ttk.Combobox(p, textvariable=self.role, values=("Manager", "Staff"), state="readonly"))
        self.mgr_box = form_field(box, "Manager", lambda p: ttk.Combobox(p, textvariable=self.manager, state="readonly"))
        ttk.Checkbutton(box, text="Active", variable=self.active, style="Card.TCheckbutton").pack(anchor="w", pady=(14, 0))
        self.save_btn = ttk.Button(box, text="Save changes", style="Primary.TButton", command=self.save)
        self.save_btn.pack(fill="x", pady=(18, 0))
        self.save_btn.state(["disabled"])
        self.restyle()

    def restyle(self):
        self.tree.tag_configure("mine", background=T["tint_mine"])

    def refresh(self):
        try:
            df = self.app.db.query(
                "SELECT Employee_ID, Employee_Name, Role, Manager_ID, Manager_Name, Phone, Email, Is_Active, Sales_Count, Revenue "
                "FROM dbo.vw_TeamOverview ORDER BY Employee_ID")
        except pyodbc.Error as e:
            messagebox.showerror("Database", clean_error(e))
            return
        me = self.app.user["id"]
        fill_tree(self.tree, df, money_cols=("Revenue",),
                  tag_fn=lambda r: "mine" if r.get("Manager_ID") == me else "")
        mgrs = df[(df["Role"] == "Manager") & (df["Is_Active"] == True)]        # noqa: E712
        self.mgr_box["values"] = [f"{r['Employee_ID']} - {r['Employee_Name']}" for r in mgrs.to_dict("records")]

    def on_select(self, _event=None):
        sel = self.tree.selection()
        v = selected_values(self.tree)
        if v:
            self.name.set(v[1])
            self.role.set(v[2])
            self.phone.set(v[4])
            self.email.set(v[5])
            self.active.set(v[6] == "Yes")
            for opt in self.mgr_box["values"]:
                if opt.split(" - ", 1)[1] == v[3]:
                    self.manager.set(opt)
                    break
            else:
                self.manager.set("")
            mine = "mine" in self.tree.item(sel[0], "tags")
            self.save_btn.state(["!disabled"] if mine else ["disabled"])
            self.hint.config(text=f"Employee #{v[0]}" + ("" if mine else " - view only, not in your team"))

    def save(self):
        v = selected_values(self.tree)
        if not v:
            messagebox.showinfo("Team", "Select an employee first.")
            return
        mgr = int(self.manager.get().split(" - ", 1)[0]) if self.manager.get() else None
        emp_id, me = int(v[0]), self.app.user["id"]
        active = 1 if self.active.get() else 0
        try:
            self.check_rules(emp_id, self.role.get(), mgr, active)
            with self.app.db.transaction() as cur:              # the trigger writes the change to Audit_Log
                cur.execute("UPDATE dbo.Employees SET Name = ?, Phone = ?, Email = ?, Role = ?, Manager_ID = ?, Is_Active = ? "
                            "WHERE Employee_ID = ? AND Manager_ID = ?",     # only his direct reports
                            (self.name.get().strip(), self.phone.get().strip(), self.email.get().strip(),
                             self.role.get(), mgr, active, emp_id, me))
                if cur.rowcount == 0:
                    raise ValueError("You can only edit employees who report directly to you.")
        except pyodbc.Error as e:
            messagebox.showerror("Not saved", clean_error(e))
            return
        except ValueError as e:
            messagebox.showerror("Not saved", str(e))
            return
        self.app.refresh_all()
        self.app.toast("Employee saved - the change is in the activity feed")

    def check_rules(self, emp_id, role, mgr, active):
        """Hierarchy rules (the database has the NOT NULL / CHECK / FOREIGN KEY rules, these are the rest)."""
        db = self.app.db
        if mgr is not None:
            if mgr == emp_id:
                raise ValueError("An employee cannot be his own manager.")
            ok = db.query("SELECT 1 AS x FROM dbo.Employees WHERE Employee_ID = ? AND Role = 'Manager' AND Is_Active = 1", (mgr,))
            if ok.empty:
                raise ValueError("The new manager must be an active employee with the Manager role.")
            loop = db.query(
                ";WITH Below AS (SELECT Employee_ID FROM dbo.Employees WHERE Manager_ID = ? "
                "UNION ALL SELECT e.Employee_ID FROM dbo.Employees AS e JOIN Below AS b ON e.Manager_ID = b.Employee_ID) "
                "SELECT 1 AS x FROM Below WHERE Employee_ID = ?", (emp_id, mgr))
            if not loop.empty:
                raise ValueError("This change would create a loop in the management hierarchy.")
        if role == "Staff" or not active:
            team = db.query("SELECT 1 AS x FROM dbo.Employees WHERE Manager_ID = ? AND Is_Active = 1", (emp_id,))
            if not team.empty:
                raise ValueError("Move this employee's active team to another manager first.")


# ----------------------------------------------------------------------------- application window
class App(tk.Tk):
    def __init__(self):
        super().__init__()
        self.title("Retail & Inventory Management System")
        self.geometry("1260x800")
        self.minsize(1060, 700)
        pick_font()
        self.theme = "light"
        apply_theme(self, self.theme)
        self.user = None
        self.db = None
        self.pages, self.nav = {}, {}
        self.current = None
        self._timer = None
        self._toast_job = None
        self._theme_btns = []
        self.show_login()

    def clear(self):
        if self._timer:
            self.after_cancel(self._timer)
            self._timer = None
        for w in self.winfo_children():
            w.destroy()
        self.pages, self.nav, self._theme_btns = {}, {}, []

    # ---- light / dark
    def theme_text(self):
        return "Dark mode" if self.theme == "light" else "Light mode"

    def toggle_theme(self):
        self.theme = "dark" if self.theme == "light" else "light"
        apply_theme(self, self.theme)
        for b in self._theme_btns:
            b.config(text=self.theme_text())
        for p in self.pages.values():
            p.restyle()

    # ---- login
    def show_login(self):
        self.clear()
        if self.db:
            self.db.close()
        self.db, self.user = None, None
        self.columnconfigure(0, weight=1, uniform="login")
        self.columnconfigure(1, weight=1, uniform="login")
        self.rowconfigure(0, weight=1)

        panel = ttk.Frame(self, style="Hero.TFrame", padding=(56, 48))
        panel.grid(row=0, column=0, sticky="nsew")
        ttk.Label(panel, text="RETAIL & INVENTORY", style="Hero.Eyebrow.TLabel").pack(anchor="w")
        ttk.Label(panel, text="Every item, every sale - on the record.", style="Hero.Big.TLabel",
                  wraplength=380, justify="left").pack(anchor="w", pady=(14, 28))
        for line in ("Stock only moves through recorded movements, so the count always adds up.",
                     "Every edit is logged with who made it and what changed.",
                     "Staff run daily sales. Managers edit their own team."):
            ttk.Label(panel, text=line, style="Hero.TLabel", wraplength=380, justify="left").pack(anchor="w", pady=5)

        right = ttk.Frame(self)
        right.grid(row=0, column=1, sticky="nsew")
        b = ttk.Button(right, text=self.theme_text(), style="Link.TButton", command=self.toggle_theme)
        b.place(relx=1.0, x=-20, y=16, anchor="ne")
        self._theme_btns.append(b)
        form = ttk.Frame(right)
        form.place(relx=0.5, rely=0.47, anchor="center")
        ttk.Label(form, text="Sign in", style="H1.TLabel").pack(anchor="w")
        ttk.Label(form, text="Use your employee username.", style="Muted.TLabel").pack(anchor="w", pady=(2, 18))
        self.u, self.p = tk.StringVar(), tk.StringVar()
        ttk.Label(form, text="Username", style="Muted.TLabel").pack(anchor="w", pady=(0, 3))
        e = ttk.Entry(form, textvariable=self.u, width=32)
        e.pack(fill="x")
        ttk.Label(form, text="Password", style="Muted.TLabel").pack(anchor="w", pady=(14, 3))
        pw = ttk.Entry(form, textvariable=self.p, show="*", width=32)
        pw.pack(fill="x")
        ttk.Button(form, text="Sign in", style="Primary.TButton", command=self.login).pack(fill="x", pady=(22, 0))
        pw.bind("<Return>", lambda _e: self.login())
        e.bind("<Return>", lambda _e: pw.focus_set())
        e.focus_set()

    def login(self):
        try:
            boot = Db("login")
            try:
                df = boot.query("SELECT Employee_ID, Name, Role, Manager_ID FROM dbo.fn_Login(?, ?)", (self.u.get().strip(), self.p.get()))
            finally:
                boot.close()
        except pyodbc.Error as e:
            messagebox.showerror("Login", clean_error(e))
            return
        if df.empty:
            messagebox.showerror("Login", "Invalid username or password.")
            return
        r = df.iloc[0]
        self.user = {"id": int(r["Employee_ID"]), "name": r["Name"], "role": r["Role"]}
        try:
            self.db = Db(self.user["role"])            # reconnect with the SQL user that matches the role
            self.db.set_actor(self.user["id"])         # so the audit triggers know who is acting
        except pyodbc.Error as e:
            messagebox.showerror("Connection", clean_error(e))
            return
        self.show_main()

    # ---- main screen: sidebar + page
    def show_main(self):
        self.clear()
        self.columnconfigure(0, weight=0, uniform="")
        self.columnconfigure(1, weight=1, uniform="")
        self.rowconfigure(0, weight=1)

        side = ttk.Frame(self, style="Side.TFrame", width=220)
        side.grid(row=0, column=0, sticky="ns")
        side.pack_propagate(False)
        ttk.Label(side, text="Retail & Inventory", style="Side.Brand.TLabel").pack(anchor="w", padx=20, pady=(26, 2))
        ttk.Label(side, text="Stock, sales and team", style="Side.Muted.TLabel").pack(anchor="w", padx=20, pady=(0, 26))

        main = ttk.Frame(self)
        main.grid(row=0, column=1, sticky="nsew", padx=28, pady=22)
        main.columnconfigure(0, weight=1)
        main.rowconfigure(1, weight=1)
        head = ttk.Frame(main)
        head.grid(row=0, column=0, sticky="ew", pady=(0, 16))
        self.title_lbl = ttk.Label(head, text="", style="H1.TLabel")
        self.title_lbl.pack(side="left")
        ttk.Button(head, text="Refresh now", style="Link.TButton", command=self.refresh_all).pack(side="right")
        self.status_lbl = ttk.Label(head, text="", style="Muted.TLabel")
        self.status_lbl.pack(side="right", padx=6)
        self.toast_lbl = ttk.Label(head, text="", style="Toast.TLabel")
        self.toast_lbl.pack(side="right", padx=18)

        body = ttk.Frame(main)
        body.grid(row=1, column=0, sticky="nsew")
        body.columnconfigure(0, weight=1)
        body.rowconfigure(0, weight=1)
        self.pages = {"Dashboard": DashboardTab(body, self), "Sales": SalesTab(body, self),
                      "Products": ProductsTab(body, self)}
        if self.user["role"] == "Manager":
            self.pages["Team"] = TeamTab(body, self)
        for name, page in self.pages.items():
            page.grid(row=0, column=0, sticky="nsew")
            btn = ttk.Button(side, text=name, style="Nav.TButton", command=lambda n=name: self.go(n))
            btn.pack(fill="x", padx=10, pady=1)
            self.nav[name] = btn

        # bottom of the sidebar: who is signed in, theme, logout
        foot = ttk.Frame(side, style="Side.TFrame")
        foot.pack(side="bottom", fill="x", padx=10, pady=18)
        ttk.Button(foot, text="Log out", style="Nav.TButton", command=self.show_login).pack(fill="x")
        tb = ttk.Button(foot, text=self.theme_text(), style="Nav.TButton", command=self.toggle_theme)
        tb.pack(fill="x")
        self._theme_btns.append(tb)
        ttk.Label(foot, text=self.user["name"], style="Side.TLabel", font=F(10, "bold")).pack(anchor="w", padx=18, pady=(14, 0))
        ttk.Label(foot, text=self.user["role"], style="Side.Muted.TLabel").pack(anchor="w", padx=18)

        self.refresh_all()
        self.go("Dashboard")
        self._timer = self.after(REFRESH_MS, self.auto_refresh)

    def go(self, name):
        self.current = name
        self.pages[name].tkraise()
        self.title_lbl.config(text=name)
        for n, btn in self.nav.items():
            btn.configure(style="NavOn.TButton" if n == name else "Nav.TButton")

    def set_status(self, text):
        if self.db and hasattr(self, "status_lbl"):
            self.status_lbl.config(text=text)

    def toast(self, text, ms=4000):
        """A short confirmation in the header (replaces the pop-up for successful saves)."""
        self.toast_lbl.config(text=text)
        if self._toast_job:
            self.after_cancel(self._toast_job)
        self._toast_job = self.after(ms, lambda: self.toast_lbl.config(text=""))

    def refresh_all(self):
        for page in self.pages.values():
            page.refresh()

    def auto_refresh(self):
        if self.db:
            self.pages["Dashboard"].refresh()
            self._timer = self.after(REFRESH_MS, self.auto_refresh)


if __name__ == "__main__":
    App().mainloop()
