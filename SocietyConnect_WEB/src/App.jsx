import { lazy, Suspense } from "react";
import { Navigate, Route, Routes } from "react-router-dom";
import { useAuth } from "./lib/auth.jsx";
import Shell from "./layout/Shell.jsx";
import { Empty, Loading } from "./ui/kit.jsx";
import { LoginPage, RegisterPage } from "./pages/auth.jsx";

// pages are split so that the sign-in screen stays small
const page = (loader, name = "default") => lazy(() => loader().then((m) => ({ default: m[name] })));
const dashboards = () => import("./pages/dashboards.jsx");
const billing = () => import("./pages/billing.jsx");
const community = () => import("./pages/community.jsx");
const operations = () => import("./pages/operations.jsx");
const admin = () => import("./pages/admin.jsx");
const complaints = () => import("./pages/complaints.jsx");
const visitors = () => import("./pages/visitors.jsx");
const account = () => import("./pages/account.jsx");

const Dashboard = page(dashboards);
const Gate = page(() => import("./pages/gate.jsx"));
const ResourcePage = page(() => import("./pages/ResourcePage.jsx"));
const Bills = page(billing, "BillsPage");
const Approvals = page(billing, "ApprovalsPage");
const Receipts = page(billing, "ReceiptsPage");
const Ledger = page(billing, "LedgerPage");
const Complaints = page(complaints, "ComplaintsPage");
const Complaint = page(complaints, "ComplaintPage");
const Visitors = page(visitors, "VisitorsPage");
const Amenities = page(() => import("./pages/amenities.jsx"));
const Notices = page(community, "NoticesPage");
const Polls = page(community, "PollsPage");
const Events = page(community, "EventsPage");
const Marketplace = page(community, "MarketplacePage");
const LostFound = page(community, "LostFoundPage");
const Messages = page(community, "MessagesPage");
const Documents = page(community, "DocumentsPage");
const Sos = page(operations, "SosPage");
const Helpers = page(operations, "HelpersPage");
const Parking = page(operations, "ParkingPage");
const Attendance = page(operations, "AttendancePage");
const Expenses = page(operations, "ExpensesPage");
const Users = page(admin, "UsersPage");
const Permissions = page(admin, "PermissionsPage");
const Reports = page(admin, "ReportsPage");
const Settings = page(admin, "SettingsPage");
const Profile = page(account, "ProfilePage");
const Notifications = page(account, "NotificationsPage");

/** Renders a page only when the role may open it. */
function Guard({ entity, roles, children }) {
  const { can, role } = useAuth();
  if ((entity && !can(entity)) || (roles && !roles.includes(role))) {
    return <Empty title="Page not available" text="You do not have access to this page." />;
  }
  return children;
}

export default function App() {
  const { user, ready, societyId, role } = useAuth();
  if (!ready) return <div className="boot"><Loading text="Starting SocietyConnect…" /></div>;
  if (!user) {
    return (
      <Routes>
        <Route path="/login" element={<LoginPage />} />
        <Route path="/register" element={<RegisterPage />} />
        <Route path="*" element={<Navigate to="/login" replace />} />
      </Routes>
    );
  }
  const home = role === "security" ? "/gate" : "/dashboard";
  // an administrator without any society starts by creating one
  const needsSociety = !societyId;
  const guard = (element, props) => <Guard {...props}>{element}</Guard>;
  const route = (path, element, props) => <Route path={path} element={<Suspense fallback={<Loading />}>{guard(element, props)}</Suspense>} />;

  return (
    <Routes>
      <Route element={<Shell />}>
        {route("/dashboard", needsSociety ? <Navigate to="/r/societies" replace /> : <Dashboard />, { roles: ["admin", "committee", "resident", "security"] })}
        {route("/gate", <Gate />, { roles: ["security", "admin"] })}
        {route("/r/:entity", <ResourcePage />)}
        {route("/bills", <Bills />, { entity: "bills" })}
        {route("/approvals", <Approvals />, { roles: ["admin"] })}
        {route("/receipts", <Receipts />, { entity: "receipts" })}
        {route("/ledger", <Ledger />, { entity: "bills" })}
        {route("/complaints", <Complaints />, { entity: "complaints" })}
        {route("/complaints/:id", <Complaint />, { entity: "complaints" })}
        {route("/visitors", <Visitors />, { entity: "visitors" })}
        {route("/amenities", <Amenities />, { entity: "amenities" })}
        {route("/notices", <Notices />, { entity: "announcements" })}
        {route("/polls", <Polls />, { entity: "polls" })}
        {route("/events", <Events />, { entity: "events" })}
        {route("/marketplace", <Marketplace />, { entity: "listings" })}
        {route("/lost-found", <LostFound />, { entity: "lost_found" })}
        {route("/messages", <Messages />)}
        {route("/documents", <Documents />, { entity: "documents" })}
        {route("/sos", <Sos />, { entity: "alerts" })}
        {route("/helpers", <Helpers />, { entity: "helpers" })}
        {route("/parking", <Parking />, { entity: "parking" })}
        {route("/attendance", <Attendance />, { entity: "attendance" })}
        {route("/expenses", <Expenses />, { entity: "expenses" })}
        {route("/users", <Users />, { roles: ["admin"] })}
        {route("/permissions", <Permissions />, { roles: ["admin"] })}
        {route("/reports", <Reports />, { roles: ["admin", "committee"] })}
        {route("/settings", <Settings />, { roles: ["admin"] })}
        {route("/profile", <Profile />)}
        {route("/notifications", <Notifications />)}
      </Route>
      <Route path="*" element={<Navigate to={needsSociety ? "/r/societies" : home} replace />} />
    </Routes>
  );
}
