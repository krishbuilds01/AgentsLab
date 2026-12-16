import SwiftUI
import UIKit
import WebKit

struct WebContainerView: UIViewRepresentable {
    let activeWebView: WKWebView?
    let backgroundGmailViews: [WKWebView]

    func makeUIView(context: Context) -> ContainerUIView {
        ContainerUIView()
    }

    func updateUIView(_ uiView: ContainerUIView, context: Context) {
        uiView.sync(activeWebView: activeWebView, backgroundGmailViews: backgroundGmailViews)
    }

    final class ContainerUIView: UIView {
        private let backgroundHost = UIView()
        private let activeHost = UIView()

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundHost.alpha = 0.001
            backgroundHost.isUserInteractionEnabled = false
            backgroundHost.translatesAutoresizingMaskIntoConstraints = false
            activeHost.backgroundColor = .systemBackground
            activeHost.translatesAutoresizingMaskIntoConstraints = false

            addSubview(backgroundHost)
            addSubview(activeHost)

            NSLayoutConstraint.activate([
                backgroundHost.topAnchor.constraint(equalTo: topAnchor),
                backgroundHost.bottomAnchor.constraint(equalTo: bottomAnchor),
                backgroundHost.leadingAnchor.constraint(equalTo: leadingAnchor),
                backgroundHost.trailingAnchor.constraint(equalTo: trailingAnchor),
                activeHost.topAnchor.constraint(equalTo: topAnchor),
                activeHost.bottomAnchor.constraint(equalTo: bottomAnchor),
                activeHost.leadingAnchor.constraint(equalTo: leadingAnchor),
                activeHost.trailingAnchor.constraint(equalTo: trailingAnchor)
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        func sync(activeWebView: WKWebView?, backgroundGmailViews: [WKWebView]) {
            for sub in backgroundHost.subviews where !backgroundGmailViews.contains(where: { $0 === sub }) {
                sub.removeFromSuperview()
            }
            for wv in backgroundGmailViews {
                wv.isHidden = false
                if wv.superview !== backgroundHost {
                    wv.removeFromSuperview()
                    wv.translatesAutoresizingMaskIntoConstraints = false
                    backgroundHost.addSubview(wv)
                    NSLayoutConstraint.activate([
                        wv.topAnchor.constraint(equalTo: backgroundHost.topAnchor),
                        wv.bottomAnchor.constraint(equalTo: backgroundHost.bottomAnchor),
                        wv.leadingAnchor.constraint(equalTo: backgroundHost.leadingAnchor),
                        wv.trailingAnchor.constraint(equalTo: backgroundHost.trailingAnchor)
                    ])
                }
            }

            for sub in activeHost.subviews where sub !== activeWebView {
                sub.isHidden = true
            }
            if let activeWebView {
                if activeWebView.superview !== activeHost {
                    activeWebView.removeFromSuperview()
                    activeWebView.translatesAutoresizingMaskIntoConstraints = false
                    activeHost.addSubview(activeWebView)
                    NSLayoutConstraint.activate([
                        activeWebView.topAnchor.constraint(equalTo: activeHost.topAnchor),
                        activeWebView.bottomAnchor.constraint(equalTo: activeHost.bottomAnchor),
                        activeWebView.leadingAnchor.constraint(equalTo: activeHost.leadingAnchor),
                        activeWebView.trailingAnchor.constraint(equalTo: activeHost.trailingAnchor)
                    ])
                }
                activeWebView.isHidden = false
            }
        }
    }
}
