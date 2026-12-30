package dev.cockpit.driver;

import static org.junit.Assert.assertTrue;

import android.accessibilityservice.AccessibilityService;
import android.accessibilityservice.AccessibilityServiceInfo;
import android.app.Instrumentation;
import android.app.UiAutomation;
import android.content.pm.ApplicationInfo;
import android.graphics.Rect;
import android.os.Bundle;
import android.os.SystemClock;
import android.util.Base64;
import android.util.Xml;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.accessibility.AccessibilityWindowInfo;

import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;

import org.junit.Test;
import org.junit.runner.RunWith;
import org.xmlpull.v1.XmlSerializer;

import java.io.File;
import java.io.FileOutputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;

@RunWith(AndroidJUnit4.class)
public final class CockpitDriverTest {
    private static final long SYSTEM_DIALOG_TIMEOUT_MILLIS = 5000;
    private static final long SYSTEM_DIALOG_STEP_DELAY_MILLIS = 150;
    private static final String[] ACCEPT_DIALOG_IDS = {
            "android:id/aerr_wait",
            "com.android.permissioncontroller:id/permission_allow_button",
            "com.android.permissioncontroller:id/permission_allow_foreground_only_button",
            "com.android.permissioncontroller:id/permission_allow_one_time_button",
            "com.android.permissioncontroller:id/permission_allow_always_button",
            "com.google.android.permissioncontroller:id/permission_allow_button",
            "com.google.android.permissioncontroller:id/permission_allow_foreground_only_button",
            "com.google.android.permissioncontroller:id/permission_allow_one_time_button",
            "com.android.packageinstaller:id/permission_allow_button",
            "android:id/button1"
    };
    private static final String[] DISMISS_DIALOG_IDS = {
            "android:id/aerr_close",
            "com.android.permissioncontroller:id/permission_deny_button",
            "com.android.permissioncontroller:id/permission_deny_and_dont_ask_again_button",
            "com.google.android.permissioncontroller:id/permission_deny_button",
            "com.google.android.permissioncontroller:id/permission_deny_and_dont_ask_again_button",
            "com.android.packageinstaller:id/permission_deny_button",
            "android:id/button2"
    };
    private static final String[] ACCEPT_DIALOG_TEXT = {
            "Wait", "Allow", "ALLOW", "While using the app", "Only this time", "OK",
            "Next", "Start now", "Share", "Share screen", "Share this app"
    };
    private static final String[] DISMISS_DIALOG_TEXT = {
            "Close app", "Deny", "DENY", "Don't allow", "Don\u2019t allow", "Cancel", "CANCEL"
    };

    @Test
    public void dumpUiTree() throws Exception {
        Instrumentation instrumentation = InstrumentationRegistry.getInstrumentation();
        UiAutomation automation = configuredAutomation(instrumentation);

        Bundle arguments = InstrumentationRegistry.getArguments();
        int maxDepth = boundedInteger(arguments.getString("maxDepth"), 16, 1, 64);
        int maxNodes = boundedInteger(arguments.getString("maxNodes"), 2000, 1, 10000);
        File filesDir = instrumentation.getTargetContext().getFilesDir();
        File output = resolveOutputFile(filesDir, arguments.getString("outputFile"));
        File tempOutput = File.createTempFile("window-", ".tmp", filesDir);
        int count;
        List<AccessibilityNodeInfo> roots = roots(automation);
        try {
            try (OutputStream stream = new FileOutputStream(tempOutput, false)) {
                count = writeHierarchy(stream, roots, maxDepth, maxNodes);
            }
            assertTrue("No accessible UI roots were returned", count > 0);
            if (!tempOutput.renameTo(output)) {
                throw new IllegalStateException("Failed to move UI tree output to " + output.getName());
            }
        } finally {
            recycleAll(roots);
            if (tempOutput.exists()) {
                //noinspection ResultOfMethodCallIgnored
                tempOutput.delete();
            }
        }
        Bundle result = new Bundle();
        result.putString("outputFile", output.getName());
        instrumentation.sendStatus(0, result);
    }

    @Test
    public void tapSystemDialog() throws Exception {
        Instrumentation instrumentation = InstrumentationRegistry.getInstrumentation();
        UiAutomation automation = configuredAutomation(instrumentation);
        String decision = InstrumentationRegistry.getArguments().getString("decision", "accept");
        boolean dismiss = "dismiss".equals(decision);
        String appId = InstrumentationRegistry.getArguments().getString("appId", "");
        boolean handled = driveSystemDialog(
                automation,
                dismiss,
                resolveApplicationLabel(instrumentation, appId)
        );
        Bundle result = new Bundle();
        result.putString("cockpitHandled", Boolean.toString(handled));
        instrumentation.sendStatus(0, result);
    }

    /**
     * Drives bounded, known system-dialog flows without guessing at arbitrary
     * application UI. Android 14+ may split MediaProjection consent into a
     * consent sheet, an app chooser, and a final "Start now" confirmation.
     */
    private static boolean driveSystemDialog(
            UiAutomation automation,
            boolean dismiss,
            String applicationLabel
    ) {
        long deadline = SystemClock.elapsedRealtime() + SYSTEM_DIALOG_TIMEOUT_MILLIS;
        boolean handled = false;
        String projectionLabel = applicationLabel;
        do {
            List<AccessibilityNodeInfo> roots = roots(automation);
            List<AccessibilityNodeInfo> ownedChildren = new ArrayList<>();
            try {
                List<AccessibilityNodeInfo> allNodes = collectAllNodes(roots, ownedChildren, 10000);
                if (projectionLabel == null) {
                    projectionLabel = mediaProjectionAppLabel(allNodes);
                }
                AccessibilityNodeInfo match = findBestMatch(
                        allNodes,
                        dismiss ? DISMISS_DIALOG_IDS : ACCEPT_DIALOG_IDS,
                        dismiss ? DISMISS_DIALOG_TEXT : ACCEPT_DIALOG_TEXT,
                        false
                );
                if (match != null && click(match)) {
                    handled = true;
                    SystemClock.sleep(SYSTEM_DIALOG_STEP_DELAY_MILLIS);
                    continue;
                }

                if (!dismiss) {
                    AccessibilityNodeInfo app = findMediaProjectionApp(allNodes, projectionLabel);
                    if (app != null && click(app)) {
                        handled = true;
                        SystemClock.sleep(SYSTEM_DIALOG_STEP_DELAY_MILLIS);
                        continue;
                    }
                } else if (isSystemOverlay(roots)) {
                    // A system chooser may not expose a Cancel button. Back is the
                    // safe neutral action for an incidental blocker.
                    if (automation.performGlobalAction(AccessibilityService.GLOBAL_ACTION_BACK)) {
                        handled = true;
                    }
                }
                break;
            } finally {
                recycleAll(ownedChildren);
                recycleAll(roots);
            }
        } while (SystemClock.elapsedRealtime() < deadline);
        return handled;
    }

    private static String resolveApplicationLabel(Instrumentation instrumentation, String appId) {
        if (appId == null || appId.trim().isEmpty()) {
            return null;
        }
        try {
            ApplicationInfo info = instrumentation.getTargetContext()
                    .getPackageManager()
                    .getApplicationInfo(appId.trim(), 0);
            CharSequence label = info.loadLabel(
                    instrumentation.getTargetContext().getPackageManager()
            );
            return label == null ? null : label.toString().trim();
        } catch (Exception ignored) {
            return null;
        }
    }

    private static AccessibilityNodeInfo findMediaProjectionApp(
            List<AccessibilityNodeInfo> nodes,
            String label
    ) {
        if (label == null || label.isEmpty()) {
            return null;
        }
        for (AccessibilityNodeInfo node : nodes) {
            if (!node.isVisibleToUser() || !node.isEnabled() || !isSystemNode(node)) {
                continue;
            }
            if (matches(node.getText(), label, false)
                    || matches(node.getContentDescription(), label, false)) {
                return node;
            }
        }
        return null;
    }

    private static String mediaProjectionAppLabel(List<AccessibilityNodeInfo> nodes) {
        for (AccessibilityNodeInfo node : nodes) {
            CharSequence text = node.getText();
            if (text == null) {
                continue;
            }
            String value = text.toString();
            String prefix = "Share your screen with ";
            if (value.startsWith(prefix) && value.endsWith("?")) {
                return value.substring(prefix.length(), value.length() - 1).trim();
            }
        }
        return null;
    }

    private static boolean isSystemOverlay(List<AccessibilityNodeInfo> roots) {
        for (AccessibilityNodeInfo root : roots) {
            CharSequence packageName = root.getPackageName();
            if (packageName != null && isSystemNode(root)) {
                return true;
            }
        }
        return false;
    }

    @Test
    public void tapNotification() throws Exception {
        Instrumentation instrumentation = InstrumentationRegistry.getInstrumentation();
        UiAutomation automation = configuredAutomation(instrumentation);
        String text = InstrumentationRegistry.getArguments().getString("text", "").trim();
        assertTrue("Notification text is required", !text.isEmpty());
        boolean clicked = waitAndClickMatch(
                automation,
                new String[0],
                new String[]{text},
                true,
                3000
        );
        assertTrue("No matching Android notification was available", clicked);
    }

    @Test
    public void setText() throws Exception {
        Instrumentation instrumentation = InstrumentationRegistry.getInstrumentation();
        UiAutomation automation = configuredAutomation(instrumentation);
        Bundle arguments = InstrumentationRegistry.getArguments();
        String textBase64 = arguments.getString("textBase64");
        assertTrue("textBase64 argument is required", textBase64 != null);
        String decodedText = new String(
                Base64.decode(textBase64, Base64.DEFAULT),
                StandardCharsets.UTF_8
        );
        String resourceId = arguments.getString("resourceId", "").trim();
        String targetText = arguments.getString("text", "").trim();
        String contentDesc = arguments.getString("contentDesc", "").trim();

        boolean applied = false;
        AccessibilityNodeInfo focused = null;
        List<AccessibilityNodeInfo> roots = null;
        List<AccessibilityNodeInfo> ownedChildren = null;
        try {
            AccessibilityNodeInfo target = null;
            if (resourceId.isEmpty() && targetText.isEmpty() && contentDesc.isEmpty()) {
                focused = automation.findFocus(AccessibilityNodeInfo.FOCUS_INPUT);
                if (focused != null && focused.isEnabled()) {
                    target = focused;
                }
            }
            if (target == null) {
                roots = roots(automation);
                ownedChildren = new ArrayList<>();
                List<AccessibilityNodeInfo> allNodes = collectAllNodes(roots, ownedChildren, 10000);
                target = findTextTarget(allNodes, resourceId, targetText, contentDesc);
            }
            if (target != null) {
                Bundle actionArgs = new Bundle();
                actionArgs.putCharSequence(
                        AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,
                        decodedText
                );
                applied = target.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, actionArgs);
            }
        } finally {
            recycleQuietly(focused);
            if (ownedChildren != null) {
                recycleAll(ownedChildren);
            }
            if (roots != null) {
                recycleAll(roots);
            }
        }
        assertTrue("No editable Android node accepted ACTION_SET_TEXT", applied);
        Bundle result = new Bundle();
        result.putString("cockpitHandled", "true");
        instrumentation.sendStatus(0, result);
    }

    private static UiAutomation configuredAutomation(Instrumentation instrumentation) throws Exception {
        UiAutomation automation = instrumentation.getUiAutomation();
        AccessibilityServiceInfo serviceInfo = automation.getServiceInfo();
        serviceInfo.flags |= AccessibilityServiceInfo.FLAG_INCLUDE_NOT_IMPORTANT_VIEWS
                | AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS
                | AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS;
        automation.setServiceInfo(serviceInfo);
        automation.waitForIdle(200, 3000);
        return automation;
    }

    private static List<AccessibilityNodeInfo> roots(UiAutomation automation) {
        List<AccessibilityNodeInfo> roots = new ArrayList<>();
        for (AccessibilityWindowInfo window : automation.getWindows()) {
            AccessibilityNodeInfo root = window.getRoot();
            if (root != null) {
                roots.add(root);
            }
        }
        if (roots.isEmpty()) {
            AccessibilityNodeInfo root = automation.getRootInActiveWindow();
            if (root != null) {
                roots.add(root);
            }
        }
        return roots;
    }

    private static AccessibilityNodeInfo findBestMatch(
            List<AccessibilityNodeInfo> nodes,
            String[] resourceIds,
            String[] texts,
            boolean containsText
    ) {
        for (String resourceId : resourceIds) {
            for (AccessibilityNodeInfo node : nodes) {
                if (node.isVisibleToUser()
                        && node.isEnabled()
                        && resourceId.equals(node.getViewIdResourceName())) {
                    return node;
                }
            }
        }
        for (String text : texts) {
            for (AccessibilityNodeInfo node : nodes) {
                if (!node.isVisibleToUser() || !node.isEnabled() || !isSystemNode(node)) {
                    continue;
                }
                if (matches(node.getText(), text, containsText)
                        || matches(node.getContentDescription(), text, containsText)) {
                    return node;
                }
            }
        }
        return null;
    }

    private static AccessibilityNodeInfo findTextTarget(
            List<AccessibilityNodeInfo> nodes,
            String resourceId,
            String text,
            String contentDesc
    ) {
        boolean hasSelector = !resourceId.isEmpty() || !text.isEmpty() || !contentDesc.isEmpty();
        if (hasSelector) {
            for (AccessibilityNodeInfo node : nodes) {
                if (!node.isVisibleToUser() || !node.isEnabled()) {
                    continue;
                }
                if (!resourceId.isEmpty() && resourceId.equals(node.getViewIdResourceName())) {
                    return node;
                }
                if (!text.isEmpty() && matches(node.getText(), text, false)) {
                    return node;
                }
                if (!contentDesc.isEmpty()
                        && matches(node.getContentDescription(), contentDesc, false)) {
                    return node;
                }
            }
            return null;
        }
        for (AccessibilityNodeInfo node : nodes) {
            if (node.isVisibleToUser() && node.isEnabled() && node.isFocused() && node.isEditable()) {
                return node;
            }
        }
        return null;
    }

    private static boolean waitAndClickMatch(
            UiAutomation automation,
            String[] resourceIds,
            String[] texts,
            boolean containsText,
            long timeoutMillis
    ) {
        long deadline = SystemClock.elapsedRealtime() + timeoutMillis;
        do {
            List<AccessibilityNodeInfo> roots = roots(automation);
            List<AccessibilityNodeInfo> ownedChildren = new ArrayList<>();
            try {
                List<AccessibilityNodeInfo> allNodes = collectAllNodes(roots, ownedChildren, 10000);
                AccessibilityNodeInfo match = findBestMatch(
                        allNodes,
                        resourceIds,
                        texts,
                        containsText
                );
                if (match != null) {
                    return click(match);
                }
            } finally {
                recycleAll(ownedChildren);
                recycleAll(roots);
            }
            SystemClock.sleep(100);
        } while (SystemClock.elapsedRealtime() < deadline);
        return false;
    }

    private static List<AccessibilityNodeInfo> collectAllNodes(
            List<AccessibilityNodeInfo> roots,
            List<AccessibilityNodeInfo> ownedChildren,
            int maximum
    ) {
        List<AccessibilityNodeInfo> allNodes = new ArrayList<>();
        for (AccessibilityNodeInfo root : roots) {
            if (allNodes.size() >= maximum) {
                break;
            }
            allNodes.add(root);
            collectChildren(root, allNodes, ownedChildren, maximum);
        }
        return allNodes;
    }

    private static void collectChildren(
            AccessibilityNodeInfo node,
            List<AccessibilityNodeInfo> allNodes,
            List<AccessibilityNodeInfo> ownedChildren,
            int maximum
    ) {
        for (int index = 0; index < node.getChildCount() && allNodes.size() < maximum; index++) {
            AccessibilityNodeInfo child = node.getChild(index);
            if (child != null) {
                ownedChildren.add(child);
                allNodes.add(child);
                collectChildren(child, allNodes, ownedChildren, maximum);
            }
        }
    }

    private static boolean isSystemNode(AccessibilityNodeInfo node) {
        CharSequence rawPackage = node.getPackageName();
        if (rawPackage == null) {
            return false;
        }
        String packageName = rawPackage.toString();
        return "android".equals(packageName)
                || packageName.startsWith("com.android.")
                || packageName.startsWith("com.google.android.")
                || packageName.contains("permissioncontroller")
                || packageName.contains("packageinstaller")
                || packageName.contains("systemui");
    }

    private static boolean matches(CharSequence value, String expected, boolean contains) {
        if (value == null) {
            return false;
        }
        String actual = value.toString();
        return contains ? actual.contains(expected) : actual.equals(expected);
    }

    private static boolean click(AccessibilityNodeInfo node) {
        if (node.isEnabled()
                && node.isClickable()
                && node.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
            return true;
        }
        AccessibilityNodeInfo current = node.getParent();
        while (current != null) {
            if (current.isEnabled()
                    && current.isClickable()
                    && current.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
                recycleQuietly(current);
                return true;
            }
            AccessibilityNodeInfo next = current.getParent();
            recycleQuietly(current);
            current = next;
        }
        return node.performAction(AccessibilityNodeInfo.ACTION_CLICK);
    }

    private static File resolveOutputFile(File filesDir, String outputFileArg) {
        String name = outputFileArg == null ? "" : outputFileArg.trim();
        if (name.isEmpty()) {
            return new File(filesDir, "window.xml");
        }
        if (name.equals(".")
                || name.equals("..")
                || name.indexOf('/') >= 0
                || name.indexOf('\\') >= 0
                || name.indexOf(':') >= 0
                || name.indexOf('\0') >= 0
                || !new File(name).getName().equals(name)) {
            throw new IllegalArgumentException("Invalid outputFile argument: " + name);
        }
        return new File(filesDir, name);
    }

    private static void recycleAll(List<AccessibilityNodeInfo> nodes) {
        for (AccessibilityNodeInfo node : nodes) {
            recycleQuietly(node);
        }
    }

    @SuppressWarnings("deprecation")
    private static void recycleQuietly(AccessibilityNodeInfo node) {
        if (node != null) {
            try {
                node.recycle();
            } catch (IllegalStateException ignored) {
                // Already recycled by the framework.
            }
        }
    }

    private static int writeHierarchy(
            OutputStream output,
            List<AccessibilityNodeInfo> roots,
            int maxDepth,
            int maxNodes
    ) throws Exception {
        XmlSerializer serializer = Xml.newSerializer();
        serializer.setOutput(output, "UTF-8");
        serializer.startDocument("UTF-8", true);
        serializer.startTag("", "hierarchy");
        NodeBudget budget = new NodeBudget(maxNodes);
        int index = 0;
        for (AccessibilityNodeInfo root : roots) {
            if (!budget.available()) {
                break;
            }
            writeNode(serializer, root, index++, 0, maxDepth, budget);
        }
        serializer.endTag("", "hierarchy");
        serializer.endDocument();
        return budget.used();
    }

    private static void writeNode(
            XmlSerializer serializer,
            AccessibilityNodeInfo node,
            int index,
            int depth,
            int maxDepth,
            NodeBudget budget
    ) throws Exception {
        if (!budget.take()) {
            return;
        }
        Rect bounds = new Rect();
        node.getBoundsInScreen(bounds);
        serializer.startTag("", "node");
        attribute(serializer, "index", Integer.toString(index));
        attribute(serializer, "text", node.getText());
        attribute(serializer, "resource-id", node.getViewIdResourceName());
        attribute(serializer, "class", node.getClassName());
        attribute(serializer, "package", node.getPackageName());
        attribute(serializer, "content-desc", node.getContentDescription());
        attribute(serializer, "hintText", node.getHintText());
        attribute(serializer, "checkable", node.isCheckable());
        attribute(serializer, "checked", node.isChecked());
        attribute(serializer, "clickable", node.isClickable());
        attribute(serializer, "enabled", node.isEnabled());
        attribute(serializer, "focusable", node.isFocusable());
        attribute(serializer, "focused", node.isFocused());
        attribute(serializer, "scrollable", node.isScrollable());
        attribute(serializer, "long-clickable", node.isLongClickable());
        // "password=" is treated as an inline credential by the Supervisor.
        // Keep the boolean state without making the serialized XML ambiguous.
        attribute(serializer, "secure", node.isPassword());
        attribute(serializer, "selected", node.isSelected());
        attribute(serializer, "visible-to-user", node.isVisibleToUser());
        attribute(serializer, "bounds", bounds.toShortString());
        if (depth < maxDepth) {
            for (int childIndex = 0; childIndex < node.getChildCount(); childIndex++) {
                if (!budget.available()) {
                    break;
                }
                AccessibilityNodeInfo child = node.getChild(childIndex);
                if (child != null) {
                    try {
                        writeNode(serializer, child, childIndex, depth + 1, maxDepth, budget);
                    } finally {
                        recycleQuietly(child);
                    }
                }
            }
        }
        serializer.endTag("", "node");
    }

    private static void attribute(XmlSerializer serializer, String name, Object value)
            throws Exception {
        serializer.attribute("", name, value == null ? "" : value.toString());
    }

    private static int boundedInteger(String raw, int fallback, int minimum, int maximum) {
        if (raw == null) {
            return fallback;
        }
        try {
            return Math.max(minimum, Math.min(maximum, Integer.parseInt(raw)));
        } catch (NumberFormatException ignored) {
            return fallback;
        }
    }

    private static final class NodeBudget {
        private final int maximum;
        private int used;

        private NodeBudget(int maximum) {
            this.maximum = maximum;
        }

        private boolean take() {
            if (!available()) {
                return false;
            }
            used++;
            return true;
        }

        private boolean available() {
            return used < maximum;
        }

        private int used() {
            return used;
        }
    }
}
