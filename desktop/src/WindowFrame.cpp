// SPDX-License-Identifier: GPL-3.0-or-later
#include "WindowFrame.h"

#include "Platform.h"

#include <QGuiApplication>
#include <QQuickWindow>
#ifdef POSTILLA_HAS_QWINDOWKIT
#include <QWKQuick/quickwindowagent.h>

namespace {
QWK::WindowAgentBase::SystemButton systemButton(WindowFrame::Button button)
{
    switch (button) {
    case WindowFrame::Minimize: return QWK::WindowAgentBase::Minimize;
    case WindowFrame::Maximize: return QWK::WindowAgentBase::Maximize;
    case WindowFrame::Close: return QWK::WindowAgentBase::Close;
    }
    return QWK::WindowAgentBase::Unknown;
}
}
#endif

WindowFrame::WindowFrame(QObject *parent) : QObject(parent) {}

WindowFrame::~WindowFrame() = default;

void WindowFrame::setup(QQuickWindow *window, QQuickItem *titleBar)
{
#ifdef POSTILLA_HAS_QWINDOWKIT
    if (m_agent || !window || !titleBar || Platform::isMac())
        return;
    const QString platform = QGuiApplication::platformName();
    if (platform == QLatin1String("offscreen") || platform == QLatin1String("minimal"))
        return;

    m_agent = new QWK::QuickWindowAgent(this);
    m_agent->setup(window);
    m_agent->setTitleBar(titleBar);
    for (int i = 0; i < 3; ++i) {
        if (m_buttons[i])
            m_agent->setSystemButton(systemButton(Button(i)), m_buttons[i]);
    }
    for (const auto &item : std::as_const(m_interactive)) {
        if (item)
            m_agent->setHitTestVisible(item);
    }
    m_interactive.clear();
    emit activeChanged();
#else
    Q_UNUSED(window)
    Q_UNUSED(titleBar)
#endif
}

void WindowFrame::setButton(Button button, QQuickItem *item)
{
    if (button < Minimize || button > Close)
        return;
    m_buttons[button] = item;
#ifdef POSTILLA_HAS_QWINDOWKIT
    if (m_agent)
        m_agent->setSystemButton(systemButton(button), item);
#endif
}

void WindowFrame::setInteractive(QQuickItem *item)
{
    if (!item)
        return;
#ifdef POSTILLA_HAS_QWINDOWKIT
    if (m_agent) {
        m_agent->setHitTestVisible(item);
        return;
    }
#endif
    m_interactive.removeAll(nullptr);
    m_interactive.append(item);
}
