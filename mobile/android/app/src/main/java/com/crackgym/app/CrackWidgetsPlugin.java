package com.crackgym.app;

import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;
import org.json.JSONObject;

/** 앱 화면(app.jsx의 useWidgets)이 부름 */
@CapacitorPlugin(name = "CrackWidgets")
public class CrackWidgetsPlugin extends Plugin {
    @PluginMethod
    public void update(PluginCall call) {
        try {
            WidgetStore.config(getContext(), new JSONObject().put("url", call.getString("url")).put("key", call.getString("key")).put("token", call.getString("token")).put("theme", call.getString("theme", "dark")).put("week", call.getString("week", "name")));
        } catch (Exception e) { call.reject(e.getMessage()); return; }
        call.resolve();
        if (CrackWidget.placed(getContext())) new Thread(() -> { WidgetStore.fetch(getContext()); CrackWidget.renderAll(getContext()); }).start();
    }
    @PluginMethod
    public void clear(PluginCall call) { WidgetStore.clear(getContext()); CrackWidget.renderAll(getContext()); call.resolve(); }
}
