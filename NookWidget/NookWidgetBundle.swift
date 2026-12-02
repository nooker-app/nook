//
//  NookWidgetBundle.swift
//  NookWidget
//
//  Created by Tim on 7/10/26.
//

import WidgetKit
import SwiftUI

@main
struct NookWidgetBundle: WidgetBundle {
    init() {
        NookWidgetRuntime.captureRunningBundleIdentity()
    }

    var body: some Widget {
        NookWidget()
        NookLatestWidget()
        NookRecommendedWidget()
        NookRecentlyReadWidget()
    }
}
