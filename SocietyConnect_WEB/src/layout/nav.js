import {
  Activity, Archive, BadgeIndianRupee, BarChart3, Bell, Building2, CalendarCheck, CalendarDays, Car, ClipboardList, Clock,
  Contact, CreditCard, Dog, Droplets, FileClock, FileText, FolderOpen, HandHelping, Home, KeyRound, Landmark, LayoutDashboard,
  Megaphone, MessageSquare, PackageSearch, ParkingSquare, Receipt, ReceiptText, RefreshCw, Settings, ShieldAlert, ShieldCheck,
  ShoppingBag, Siren, Table2, Truck, User, UserCheck, Users, Vote, Wallet, Wrench,
} from "lucide-react";

const item = (to, text, icon, entity, badge) => ({ to, text, icon, entity, badge });

const community = [
  item("/notices", "Notice board", Megaphone, "announcements"),
  item("/documents", "Documents", FolderOpen, "documents"),
  item("/polls", "Polls", Vote, "polls"),
  item("/events", "Events", CalendarDays, "events"),
  item("/marketplace", "Marketplace", ShoppingBag, "listings"),
  item("/lost-found", "Lost and found", PackageSearch, "lost_found"),
  item("/messages", "Messages", MessageSquare, null, "messages"),
];

export const NAV = {
  admin: [
    ["Overview", [item("/dashboard", "Dashboard", LayoutDashboard)]],
    ["Residents and flats", [
      item("/r/societies", "Societies", Landmark, "societies"), item("/r/buildings", "Buildings", Building2, "buildings"),
      item("/r/flats", "Flats", Home, "flats"), item("/r/residents", "Owners and tenants", Users, "residents"),
      item("/r/family_members", "Family members", Contact, "family_members"), item("/r/shifting", "Move in and out", Truck, "shifting"),
      item("/r/tenant_renewals", "Tenant renewals", RefreshCw, "tenant_renewals", "renewals"),
      item("/parking", "Parking", ParkingSquare, "parking"), item("/r/vehicles", "Vehicles", Car, "vehicles"), item("/r/pets", "Pets", Dog, "pets"),
    ]],
    ["Billing and finance", [
      item("/r/bill_cycles", "Bill cycles", CalendarCheck, "bill_cycles"), item("/bills", "Bills", FileText, "bills"),
      item("/approvals", "Payment approvals", CreditCard, "payments", "approvals"), item("/receipts", "Receipts", Receipt, "receipts"),
      item("/expenses", "Expenses", Wallet, "expenses", "expenses"), item("/r/incomes", "Income", BadgeIndianRupee, "incomes"),
      item("/r/vendors", "Vendors", HandHelping, "vendors"), item("/ledger", "Flat ledger", Table2, "bills"),
      item("/r/billing_heads", "Billing heads", ReceiptText, "billing_heads"), item("/r/flat_charges", "Flat charges", ClipboardList, "flat_charges"),
      item("/r/expense_categories", "Expense categories", Archive, "expense_categories"),
    ]],
    ["Operations", [
      item("/complaints", "Helpdesk tickets", MessageSquare, "complaints", "complaints"), item("/visitors", "Visitors", UserCheck, "visitors"),
      item("/helpers", "Domestic help", HandHelping, "helpers"), item("/r/staff", "Staff", Users, "staff"),
      item("/attendance", "Attendance", Clock, "attendance"), item("/r/tasks", "Tasks", Wrench, "tasks"),
      item("/amenities", "Amenities", CalendarCheck, "amenities"), item("/sos", "SOS alerts", Siren, "alerts", "alerts"),
      item("/r/utilities", "Water and electricity", Droplets, "utilities"), item("/r/violations", "Parking reports", ShieldAlert, "violations"),
    ]],
    ["Community", community],
    ["Administration", [
      item("/reports", "Reports", BarChart3, "bills"), item("/users", "Users and roles", ShieldCheck, null, "users"),
      item("/permissions", "Permissions", KeyRound), item("/r/emergency_categories", "Emergency categories", ShieldAlert, "emergency_categories"),
      item("/r/emergency_contacts", "Emergency contacts", Contact, "emergency_contacts"), item("/r/audit", "Audit history", FileClock, "audit"),
      item("/settings", "Settings", Settings, "societies"),
    ]],
  ],
  committee: [
    ["Overview", [item("/dashboard", "Dashboard", LayoutDashboard)]],
    ["Finance", [
      item("/expenses", "Expenses and approvals", Wallet, "expenses", "expenses"), item("/bills", "Bills", FileText, "bills"),
      item("/receipts", "Receipts", Receipt, "receipts"), item("/r/incomes", "Income", BadgeIndianRupee, "incomes"),
      item("/r/vendors", "Vendors", HandHelping, "vendors"), item("/ledger", "Flat ledger", Table2, "bills"), item("/reports", "Reports", BarChart3, "bills"),
    ]],
    ["Operations", [
      item("/complaints", "Complaints", MessageSquare, "complaints", "complaints"), item("/visitors", "Visitors", UserCheck, "visitors", "visitors"),
      item("/amenities", "Amenities", CalendarCheck, "amenities"), item("/r/staff", "Staff", Users, "staff"),
      item("/attendance", "Attendance", Clock, "attendance"), item("/r/tasks", "Tasks", Wrench, "tasks"),
      item("/sos", "SOS", Siren, "alerts"), item("/r/utilities", "Water and electricity", Droplets, "utilities"),
    ]],
    ["Community", community],
    ["My home", [
      item("/r/family_members", "Family", Contact, "family_members"), item("/r/vehicles", "Vehicles", Car, "vehicles"),
      item("/parking", "Parking", ParkingSquare, "parking"), item("/helpers", "Domestic help", HandHelping, "helpers"),
      item("/r/pets", "Pets", Dog, "pets"), item("/r/violations", "Parking reports", ShieldAlert, "violations"),
    ]],
  ],
  resident: [
    ["Home", [item("/dashboard", "Dashboard", Home)]],
    ["My home", [
      item("/bills", "Maintenance bills", FileText, "bills"), item("/receipts", "Receipts and payments", Receipt, "receipts"),
      item("/ledger", "Ledger", Table2, "bills"), item("/complaints", "Helpdesk", MessageSquare, "complaints"),
      item("/visitors", "Visitors", UserCheck, "visitors", "visitors"), item("/helpers", "Domestic help", HandHelping, "helpers"),
      item("/amenities", "Amenities", CalendarCheck, "amenities"), item("/r/family_members", "Family", Contact, "family_members"),
      item("/r/vehicles", "Vehicles", Car, "vehicles"), item("/parking", "Parking", ParkingSquare, "parking"),
      item("/r/pets", "Pets", Dog, "pets"), item("/r/shifting", "Move in and out", Truck, "shifting"), item("/r/violations", "Parking reports", ShieldAlert, "violations"),
    ]],
    ["Community", [...community, item("/r/utilities", "Water and electricity", Droplets, "utilities"), item("/sos", "Emergency SOS", Siren, "alerts")]],
  ],
  security: [
    ["Gate", [
      item("/gate", "Gate desk", ShieldCheck), item("/visitors", "Visitor records", UserCheck, "visitors"),
      item("/r/visitor_logs", "Activity log", Activity, "visitor_logs"), item("/helpers", "Domestic help", HandHelping, "helpers"),
      item("/attendance", "Staff attendance", Clock, "attendance"), item("/r/shifting", "Shifting", Truck, "shifting"),
      item("/parking", "Parking", ParkingSquare, "parking"), item("/r/violations", "Parking reports", ShieldAlert, "violations"),
      item("/sos", "SOS and contacts", Siren, "alerts", "alerts"),
    ]],
    ["Society", [
      item("/notices", "Notices", Megaphone, "announcements"), item("/r/utilities", "Water and electricity", Droplets, "utilities"),
      item("/lost-found", "Lost and found", PackageSearch, "lost_found"), item("/documents", "Documents", FolderOpen, "documents"),
    ]],
  ],
};

export const BOTTOM_NAV = {
  resident: [item("/dashboard", "Home", Home), item("/receipts", "Receipts", Receipt), item("/complaints", "Helpdesk", MessageSquare), item("/ledger", "Ledger", Table2), item("/profile", "Profile", User)],
  security: [item("/gate", "Gate", ShieldCheck), item("/visitors", "Visitors", UserCheck), item("/helpers", "Helpers", HandHelping), item("/sos", "SOS", Siren, null, "alerts"), item("/profile", "Profile", User)],
  committee: [item("/dashboard", "Home", LayoutDashboard), item("/expenses", "Approvals", Wallet, null, "expenses"), item("/complaints", "Complaints", MessageSquare), item("/polls", "Polls", Vote), item("/profile", "Profile", User)],
  admin: [item("/dashboard", "Home", LayoutDashboard), item("/approvals", "Payments", CreditCard, null, "approvals"), item("/complaints", "Helpdesk", MessageSquare), item("/visitors", "Visitors", UserCheck), item("/profile", "Profile", Bell)],
};
