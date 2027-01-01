package com.crackgym.app;

import android.os.Bundle;
import com.getcapacitor.BridgeActivity;

public class MainActivity extends BridgeActivity {
    @Override
    public void onCreate(Bundle state) {
        registerPlugin(CrackWidgetsPlugin.class); // 홈 화면 위젯
        super.onCreate(state);
    }
}
