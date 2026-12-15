#!/usr/bin/env python3
"""Genera el documento explicativo del despliegue en PDF (reportlab).
Uso: python3 generar_pdf.py [salida.pdf]"""
import sys
from reportlab.lib.pagesizes import A4
from reportlab.lib import colors
from reportlab.lib.units import mm
from reportlab.lib.styles import ParagraphStyle
from reportlab.lib.enums import TA_LEFT, TA_CENTER
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.pdfbase.pdfmetrics import stringWidth
from reportlab.platypus import (BaseDocTemplate, PageTemplate, Frame, Paragraph, Spacer, Table,
                                TableStyle, PageBreak, KeepTogether, CondPageBreak)
from reportlab.graphics.shapes import Drawing, Rect, String, Line, Polygon, Circle

OUT = sys.argv[1] if len(sys.argv) > 1 else "Despliegue_Kubernetes_Arquitectura_Seguridad.pdf"

# ------------------------------------------------------------------ fuentes y paleta
FD = "/usr/share/fonts/truetype/dejavu/"
pdfmetrics.registerFont(TTFont("Sans", FD + "DejaVuSans.ttf"))
pdfmetrics.registerFont(TTFont("Sans-B", FD + "DejaVuSans-Bold.ttf"))
pdfmetrics.registerFont(TTFont("Sans-I", FD + "DejaVuSans-Oblique.ttf"))
pdfmetrics.registerFont(TTFont("Mono", FD + "DejaVuSansMono.ttf"))
pdfmetrics.registerFont(TTFont("Mono-B", FD + "DejaVuSansMono-Bold.ttf"))
pdfmetrics.registerFontFamily("Sans", normal="Sans", bold="Sans-B", italic="Sans-I", boldItalic="Sans-B")

C = colors.HexColor
INK, GREY, LIGHT, LINE, BG = C("#1E2330"), C("#646B7A"), C("#9AA1AE"), C("#DADDE3"), C("#F5F6F8")
WHITE = colors.white
# capas (mismos tonos que el documento original)
L1, L1b = C("#D9480F"), C("#FDEEE4")   # perímetro
L2, L2b = C("#5B4BC4"), C("#EEEBFB")   # red interna
L3, L3b = C("#0F7B5F"), C("#E3F4EE")   # SOC
L4, L4b = C("#1D5FA8"), C("#E5EEF9")   # DevSecOps
LP, LPb = C("#4A5568"), C("#EDF0F4")   # producción / neutro
ACC = C("#0E7C86")

W, H = A4
M = 18 * mm
CW = W - 2 * M   # ancho útil

# ------------------------------------------------------------------ estilos de texto
def st(name, **kw):
    base = dict(fontName="Sans", fontSize=9.6, leading=14, textColor=INK, spaceAfter=6)
    base.update(kw)
    return ParagraphStyle(name, **base)

S = {
    "h1": st("h1", fontName="Sans-B", fontSize=19, leading=24, spaceBefore=4, spaceAfter=4),
    "kicker": st("kicker", fontName="Sans-B", fontSize=8, leading=10, textColor=ACC, spaceAfter=2),
    "h2": st("h2", fontName="Sans-B", fontSize=12.5, leading=16, spaceBefore=10, spaceAfter=5),
    "h3": st("h3", fontName="Sans-B", fontSize=10.2, leading=13, spaceBefore=6, spaceAfter=3),
    "p": st("p"),
    "lead": st("lead", fontSize=11, leading=16.5, textColor=INK),
    "small": st("small", fontSize=8.2, leading=11.5, textColor=GREY),
    "cap": st("cap", fontName="Sans-I", fontSize=8, leading=11, textColor=GREY, alignment=TA_CENTER, spaceBefore=3, spaceAfter=10),
    "cell": st("cell", fontSize=8.3, leading=11, spaceAfter=0),
    "cellb": st("cellb", fontName="Sans-B", fontSize=8.3, leading=11, spaceAfter=0),
    "cellh": st("cellh", fontName="Sans-B", fontSize=8.3, leading=11, textColor=WHITE, spaceAfter=0),
    "code": st("code", fontName="Mono", fontSize=8.2, leading=11.5, textColor=C("#E6E9EF"), spaceAfter=0),
    "bullet": st("bullet", leftIndent=12, bulletIndent=2, spaceAfter=3),
}

def P(t, s="p"): return Paragraph(t, S[s])
def bullets(items, color=ACC):
    return [Paragraph(i, S["bullet"], bulletText="•") for i in items]

# ------------------------------------------------------------------ utilidades de dibujo
def fit(text, font, size, maxw, minsize=5.2):
    while size > minsize and stringWidth(text, font, size) > maxw:
        size -= 0.2
    return size

def txt(d, x, y, text, font="Sans", size=8, color=INK, anchor="start", maxw=None):
    if maxw: size = fit(text, font, size, maxw)
    d.add(String(x, y, text, fontName=font, fontSize=size, fillColor=color, textAnchor=anchor))

def rbox(d, x, y, w, h, fill, stroke=None, r=5, sw=0.8, dash=None):
    d.add(Rect(x, y, w, h, rx=r, ry=r, fillColor=fill, strokeColor=stroke,
               strokeWidth=sw if stroke else 0, strokeDashArray=dash))

def arrow(d, x1, y1, x2, y2, color=GREY, sw=1.1, head=5, label=None, lsize=6.6, loff=(4, 2)):
    d.add(Line(x1, y1, x2, y2, strokeColor=color, strokeWidth=sw))
    import math
    a = math.atan2(y2 - y1, x2 - x1)
    p1 = (x2 - head * math.cos(a) + head * 0.55 * math.sin(a), y2 - head * math.sin(a) - head * 0.55 * math.cos(a))
    p2 = (x2 - head * math.cos(a) - head * 0.55 * math.sin(a), y2 - head * math.sin(a) + head * 0.55 * math.cos(a))
    d.add(Polygon([x2, y2, p1[0], p1[1], p2[0], p2[1]], fillColor=color, strokeColor=color, strokeWidth=0.3))
    if label:
        txt(d, (x1 + x2) / 2 + loff[0], (y1 + y2) / 2 + loff[1], label, "Sans", lsize, color)

def chip(d, x, y, w, h, ns, title, lines, col, bg):
    rbox(d, x, y, w, h, WHITE, LINE, r=4, sw=0.7)
    d.add(Rect(x, y + h - 2.2, w, 2.2, fillColor=col, strokeColor=None))
    txt(d, x + 6, y + h - 12, ns.upper(), "Sans-B", 5.6, col, maxw=w - 12)
    txt(d, x + 6, y + h - 24, title, "Sans-B", 8.2, INK, maxw=w - 12)
    for i, l in enumerate(lines):
        txt(d, x + 6, y + h - 35 - i * 9, l, "Sans", 6.6, GREY, maxw=w - 12)

def pill(d, cx, y, text, fill, color, size=7.2, pad=8, h=15, font="Sans-B"):
    w = stringWidth(text, font, size) + 2 * pad
    rbox(d, cx - w / 2, y, w, h, fill, None, r=h / 2)
    txt(d, cx, y + h / 2 - size * 0.36, text, font, size, color, "middle")
    return w

# ------------------------------------------------------------------ DIAGRAMA 1: arquitectura por capas
def diag_arquitectura():
    Wd, Hd = CW, 610
    d = Drawing(Wd, Hd)
    # Internet
    pill(d, Wd / 2, Hd - 20, "Internet · usuarios externos", INK, WHITE, 7.6, 12, 18)
    arrow(d, Wd / 2, Hd - 21, Wd / 2, Hd - 44, INK, label="HTTPS 443", loff=(5, -2))
    # OPNsense
    bx, bw, by, bh = Wd / 2 - 165, 330, Hd - 92, 46
    rbox(d, bx, by, bw, bh, L1b, L1, r=6, sw=1, dash=[3, 2])
    txt(d, bx + 12, by + bh - 16, "OPNsense ×2 (CARP)", "Sans-B", 9.5, L1)
    txt(d, bx + 12, by + bh - 28, "Firewall · VLAN · VPN de administradores · Suricata IPS en WAN", "Sans", 7, INK)
    txt(d, bx + 12, by + bh - 39, "Fuera del clúster · NAT 443/80 → NodePort de BunkerWeb", "Sans-I", 6.6, GREY)
    arrow(d, Wd / 2, by - 1, Wd / 2, by - 22, L1, label="solo a BunkerWeb", loff=(5, -2))
    # clúster
    top = by - 26
    rbox(d, 0, 0, Wd, top, BG, LIGHT, r=8, sw=0.9, dash=[4, 3])
    txt(d, 10, top - 14, "Clúster Kubernetes", "Sans-B", 8.6, INK)
    txt(d, Wd - 10, top - 14, "Calico: todo bloqueado entre zonas salvo los flujos permitidos", "Sans", 6.8, GREY, "end")
    bands = [
        ("CAPA 1", "Perímetro", "DMZ", L1, L1b, [
            ("perimetro", "BunkerWeb", ["WAF OWASP CRS · TLS · antibots", "único servicio publicado"]),
            ("sensores (todos los nodos)", "Suricata + agente Wazuh", ["DaemonSet · IDS entre zonas", "FIM, inventario, registros"])]),
        ("CAPA 2", "Red interna", "Zero Trust", L2, L2b, [
            ("identidad", "Keycloak", ["SSO · MFA · OIDC", "+ PostgreSQL propia"]),
            ("gestion", "Guacamole", ["bastión SSH / RDP / VNC", "graba las sesiones"]),
            ("backup", "Restic rest-server", ["repositorio append-only", "copias inmutables"])]),
        ("PROD.", "Servidores", "y BBDD", LP, LPb, [
            ("apps", "Aplicación", ["solo imágenes firmadas", "tráfico solo desde BunkerWeb"]),
            ("bbdd", "PostgreSQL", ["solo acepta a apps", "disco cifrado (LUKS)"])]),
        ("CAPA 3", "SOC", "24/7", L3, L3b, [
            ("wazuh", "Wazuh", ["indexer · managers · panel", "SIEM · EDR · vulnerabilidades"]),
            ("soc", "Shuffle", ["SOAR · orborus", "respuesta automática"])]),
        ("CAPA 4", "DevSecOps", "código", L4, L4b, [
            ("desarrollo", "GitLab CE", ["repo · CI/CD · registro", "SAST · secretos"]),
            ("runners", "Runners", ["Trivy · ZAP · kaniko", "Cosign · aislados"]),
            ("secretos", "OpenBao", ["Raft ×3 · KV", "transit (clave Cosign)"]),
            ("kyverno", "Kyverno", ["verifica firmas", "en producción"])]),
    ]
    bh, gap = 84, 8
    y = top - 26 - bh
    for tag, name, sub, col, bg, chips in bands:
        rbox(d, 8, y, Wd - 16, bh, bg, None, r=6)
        d.add(Rect(8, y, 3.2, bh, fillColor=col, strokeColor=None))
        txt(d, 20, y + bh - 18, tag, "Sans-B", 6.4, col)
        txt(d, 20, y + bh - 31, name, "Sans-B", 9.4, INK, maxw=78)
        txt(d, 20, y + bh - 42, sub, "Sans", 7, GREY)
        x0, x1 = 104, Wd - 16
        n = len(chips); cg = 6
        cw = (x1 - x0 - cg * (n - 1)) / n
        for i, (ns, t, ls) in enumerate(chips):
            chip(d, x0 + i * (cw + cg), y + 9, cw, bh - 18, ns, t, ls, col, bg)
        y -= bh + gap
    return d

# ------------------------------------------------------------------ DIAGRAMA 2: máquinas (perfil ha)
NODES_HA = [
    ("control-plane", "API · etcd · scheduler", INK, ["kube-apiserver", "etcd", "CoreDNS", "Calico"], "NodePort 80 · 443 · 514 · 1514 · 1515"),
    ("worker 1 · DMZ + gestión", "zona-dmz · zona-gestion", L1, ["BunkerWeb ×2", "Guacamole + guacd", "guacamole-postgres"], ""),
    ("worker 2 · seguridad", "zona-seguridad", L3, ["wazuh-indexer", "manager master", "manager worker", "wazuh-dashboard", "Shuffle ×3", "OpenSearch"], ""),
    ("worker 3 · servidores + BBDD", "zona-servidores · zona-bbdd", L2, ["Keycloak #1", "openbao-0", "demo-app", "appdb (PostgreSQL)"], ""),
    ("worker 4 · servidores + backup", "zona-servidores · zona-backup", L2, ["Keycloak #2", "openbao-1", "demo-app", "rest-server"], ""),
    ("worker 5 · servidores", "zona-servidores", L2, ["openbao-2", "keycloak-postgres"], ""),
    ("worker 6 · desarrollo", "zona-desarrollo", L4, ["GitLab CE", "sidecar de auditoría", "restic-gitlab (cron)"], ""),
    ("worker 7 · runners", "zona-runners · taint dedicado", L4, ["runner CI", "runner producción", "jobs: Trivy · ZAP", "jobs: kaniko · Cosign"], ""),
]

def node_box(d, x, y, w, h, name, labels, col, pods, note, daemon=True):
    rbox(d, x, y, w, h, WHITE, LINE, r=6, sw=0.8)
    d.add(Rect(x, y + h - 26, w, 26, rx=6, ry=6, fillColor=col, strokeColor=None))
    d.add(Rect(x, y + h - 26, w, 8, fillColor=col, strokeColor=None))
    txt(d, x + 9, y + h - 12, name, "Sans-B", 8.2, WHITE, maxw=w - 18)
    txt(d, x + 9, y + h - 22, labels, "Sans", 6.2, C("#EEF1F6"), maxw=w - 18)
    # pods como chips que fluyen
    cx, cy, ch = x + 8, y + h - 44, 13
    for p in pods:
        pw = stringWidth(p, "Sans", 6.6) + 12
        if cx + pw > x + w - 8:
            cx, cy = x + 8, cy - ch - 4
        rbox(d, cx, cy, pw, ch, BG, LINE, r=3, sw=0.5)
        txt(d, cx + 6, cy + 4, p, "Sans", 6.6, INK)
        cx += pw + 4
    if note:
        txt(d, x + 9, y + 21, note, "Sans-I", 6.2, GREY, maxw=w - 18)
    if daemon:
        d.add(Line(x + 8, y + 15, x + w - 8, y + 15, strokeColor=LINE, strokeWidth=0.5, strokeDashArray=[2, 2]))
        txt(d, x + 9, y + 5, "DaemonSet en el nodo: agente Wazuh · Suricata", "Sans", 6, L3, maxw=w - 18)

def diag_maquinas_ha():
    cols, nw, nh, gx, gy = 2, (CW - 10) / 2, 92, 10, 10
    rows = (len(NODES_HA) + 1) // 2
    d = Drawing(CW, rows * (nh + gy))
    for i, n in enumerate(NODES_HA):
        r, c = divmod(i, cols)
        x = c * (nw + gx)
        y = (rows - 1 - r) * (nh + gy) + gy / 2
        node_box(d, x, y, nw, nh, *n)
    return d

def diag_maquinas_lab():
    d = Drawing(CW, 118)
    nw = (CW - 10) / 2
    node_box(d, 0, 4, nw * 0.72, 110, "control-plane", "API · etcd · CoreDNS · Calico", INK,
             ["kube-apiserver", "etcd", "CoreDNS", "Calico"], "puertos 80 · 443 · 514 · 1514 · 1515 al host")
    node_box(d, nw * 0.72 + 10, 4, CW - nw * 0.72 - 10, 110, "worker · TODAS las zonas",
             "zona-dmz · gestion · servidores · bbdd · backup · seguridad · desarrollo · runners", ACC,
             ["BunkerWeb", "Keycloak", "Guacamole", "OpenBao", "rest-server", "demo-app", "appdb",
              "Wazuh (4 pods)", "Shuffle", "GitLab", "runners", "Kyverno"], "aislamiento solo lógico (NetworkPolicies)")
    return d

# ------------------------------------------------------------------ DIAGRAMA 3: servicios centrales
def diag_hubs():
    rows = [
        ("Wazuh", "SIEM y EDR", L3, L3b, "in", "Registros y alertas: todo llega a Wazuh (1514/TCP agentes · 514 syslog)",
         ["BunkerWeb", "Keycloak", "OpenBao", "GitLab", "Restic", "Suricata", "OPNsense"]),
        ("Shuffle", "SOAR", L3, L3b, "out", "Respuesta: Wazuh avisa a Shuffle (alertas de nivel ≥ 12), que actúa por API",
         ["OPNsense: bloquear IP", "Keycloak: desactivar cuenta", "Wazuh: aislar equipo", "GitLab: abrir incidencia"]),
        ("Keycloak", "IAM · SSO · MFA", L2, L2b, "out", "Identidad: todas las consolas inician sesión con Keycloak (OIDC)",
         ["Guacamole", "GitLab", "OpenBao", "Wazuh", "Shuffle"]),
        ("OpenBao", "Secretos", L4, L4b, "out", "Secretos: OpenBao entrega credenciales en el momento (8200/TCP)",
         ["Restic (auth k8s)", "Apps (auth k8s)", "Pipelines (JWT)", "Cosign (transit)"]),
    ]
    rh = 54
    d = Drawing(CW, len(rows) * rh)
    for i, (hub, sub, col, bg, direc, cap, items) in enumerate(rows):
        y = (len(rows) - 1 - i) * rh
        txt(d, 0, y + rh - 11, cap, "Sans-B", 7.3, INK, maxw=CW)
        hw, hh, hy = 96, 34, y + 6
        rbox(d, 0, hy, hw, hh, bg, col, r=5, sw=1.1)
        txt(d, hw / 2, hy + 19, hub, "Sans-B", 8.8, col, "middle")
        txt(d, hw / 2, hy + 8, sub, "Sans", 6.4, GREY, "middle")
        ax0, ax1 = hw + 4, hw + 30
        if direc == "in": arrow(d, ax1, hy + hh / 2, ax0, hy + hh / 2, col, 1.3)
        else: arrow(d, ax0, hy + hh / 2, ax1, hy + hh / 2, col, 1.3)
        x0 = ax1 + 4
        rbox(d, x0, hy, CW - x0, hh, BG, None, r=5)
        n = len(items); g = 5
        cw = (CW - x0 - 10 - g * (n - 1)) / n
        for j, it in enumerate(items):
            cx = x0 + 5 + j * (cw + g)
            rbox(d, cx, hy + 6, cw, hh - 12, WHITE, LINE, r=4, sw=0.6)
            txt(d, cx + cw / 2, hy + hh / 2 - 2.5, it, "Sans", 6.8, INK, "middle", maxw=cw - 6)
    return d

# ------------------------------------------------------------------ DIAGRAMA 4: pipeline DevSecOps
def diag_pipeline():
    steps = [
        ("1", "Push y petición de fusión", "GitLab CE", L4),
        ("2", "SAST · secretos · dependencias", "GitLab SAST · Trivy fs", L4),
        ("3", "Build + análisis de imagen", "kaniko · Trivy image", L4),
        ("4", "Ataque DAST en pruebas", "OWASP ZAP", L1),
        ("5", "Revisión por otra persona", "rama main protegida", L2),
        ("6", "Firma de la imagen", "Cosign + OpenBao transit", L3),
        ("7", "Despliegue a producción", "Kyverno verifica la firma", LP),
    ]
    per, bw, bh, gx = 4, (CW - 3 * 16) / 4, 60, 16
    d = Drawing(CW, 2 * bh + 34)
    for i, (n, t, tool, col) in enumerate(steps):
        r, c = divmod(i, per)
        x = c * (bw + gx)
        y = (1 - r) * (bh + 30) + 2
        rbox(d, x, y, bw, bh, WHITE, LINE, r=6, sw=0.8)
        d.add(Circle(x + 15, y + bh - 15, 9, fillColor=col, strokeColor=None))
        txt(d, x + 15, y + bh - 18.3, n, "Sans-B", 8.6, WHITE, "middle")
        # título en dos líneas si hace falta
        words, lines, cur = t.split(), [], ""
        for w_ in words:
            if stringWidth((cur + " " + w_).strip(), "Sans-B", 7.6) > bw - 36: lines.append(cur); cur = w_
            else: cur = (cur + " " + w_).strip()
        lines.append(cur)
        for k, l in enumerate(lines[:2]):
            txt(d, x + 30, y + bh - 13 - k * 9.5, l, "Sans-B", 7.6, INK)
        pill_w = min(bw - 12, stringWidth(tool, "Sans", 6.6) + 12)
        rbox(d, x + 6, y + 7, pill_w, 14, BG, None, r=7)
        txt(d, x + 12, y + 11.2, tool, "Sans", 6.6, col, maxw=bw - 24)
        if c < per - 1 and i < len(steps) - 1:
            arrow(d, x + bw + 2, y + bh / 2, x + bw + gx - 2, y + bh / 2, LIGHT, 1.1, 4)
    # codo de la fila 1 a la 2
    y1 = (bh + 30) + 2
    xe = 3 * (bw + gx) + bw / 2
    d.add(Line(xe, y1, xe, y1 - 14, strokeColor=LIGHT, strokeWidth=1.1))
    d.add(Line(xe, y1 - 14, bw / 2, y1 - 14, strokeColor=LIGHT, strokeWidth=1.1))
    arrow(d, bw / 2, y1 - 14, bw / 2, bh + 4, LIGHT, 1.1, 4)
    return d

# ------------------------------------------------------------------ DIAGRAMA 5: línea temporal de fases
FASES = [
    ("0", "Base", ACC), ("1", "Visibilidad", L3), ("2", "Perímetro", L1), ("3", "Identidad", L2),
    ("4", "Recuperación", L2), ("5", "Código", L4), ("6", "Automatización", L3),
]
def diag_timeline():
    d = Drawing(CW, 64)
    n = len(FASES); x0, x1 = 26, CW - 26
    step = (x1 - x0) / (n - 1)
    d.add(Line(x0, 40, x1, 40, strokeColor=LINE, strokeWidth=3))
    for i, (num, name, col) in enumerate(FASES):
        x = x0 + i * step
        d.add(Circle(x, 40, 13, fillColor=col, strokeColor=WHITE, strokeWidth=2.5))
        txt(d, x, 36.4, num, "Sans-B", 10, WHITE, "middle")
        txt(d, x, 14, name, "Sans-B", 7.4, INK, "middle")
    txt(d, x0 - 20, 58, "primero ver", "Sans-I", 6.6, GREY)
    txt(d, CW / 2, 58, "después controlar quién entra", "Sans-I", 6.6, GREY, "middle")
    txt(d, x1 + 20, 58, "por último automatizar", "Sans-I", 6.6, GREY, "end")
    return d

# ------------------------------------------------------------------ DIAGRAMA 6: proceso seguido
def diag_proceso():
    steps = [
        ("Análisis", "Lectura del PDF: 12 herramientas, 4 capas, flujos y hoja de ruta"),
        ("Mapeo", "VLAN → namespace · máquina → nodo · regla de firewall → NetworkPolicy"),
        ("Segmentación", "Zero Trust: default-deny en cada zona + solo los flujos de la tabla"),
        ("Manifiestos", "18 plantillas YAML por capa, realm de Keycloak y pipeline de CI"),
        ("Orquestación", "deploy.sh: clúster, 7 fases, pruebas y accesos de administración"),
        ("Validación", "Sintaxis del script y renderizado YAML/JSON de todas las plantillas"),
    ]
    per, bw, bh, gx = 3, (CW - 2 * 18) / 3, 56, 18
    d = Drawing(CW, 2 * bh + 22)
    cols_ = [ACC, L2, L1, L4, L3, LP]
    for i, (t, desc) in enumerate(steps):
        r, c = divmod(i, per)
        x, y = c * (bw + gx), (1 - r) * (bh + 22)
        rbox(d, x, y, bw, bh, WHITE, LINE, r=6, sw=0.8)
        d.add(Rect(x, y, 3.5, bh, fillColor=cols_[i], strokeColor=None))
        txt(d, x + 12, y + bh - 15, f"{i + 1}. {t}", "Sans-B", 8.6, cols_[i])
        words, lines, cur = desc.split(), [], ""
        for w_ in words:
            if stringWidth((cur + " " + w_).strip(), "Sans", 6.9) > bw - 20: lines.append(cur); cur = w_
            else: cur = (cur + " " + w_).strip()
        lines.append(cur)
        for k, l in enumerate(lines[:3]):
            txt(d, x + 12, y + bh - 28 - k * 9, l, "Sans", 6.9, GREY)
        if c < per - 1:
            arrow(d, x + bw + 3, y + bh / 2, x + bw + gx - 3, y + bh / 2, LIGHT, 1.1, 4)
    y1 = bh + 22
    xe = 2 * (bw + gx) + bw / 2
    d.add(Line(xe, y1, xe, y1 - 11, strokeColor=LIGHT, strokeWidth=1.1))
    d.add(Line(xe, y1 - 11, bw / 2, y1 - 11, strokeColor=LIGHT, strokeWidth=1.1))
    arrow(d, bw / 2, y1 - 11, bw / 2, bh + 2, LIGHT, 1.1, 4)
    return d

# ------------------------------------------------------------------ bloques de texto reutilizables
def table(data, widths, header=True, zebra=True, col0bold=False):
    rows = []
    for i, r in enumerate(data):
        sty = "cellh" if header and i == 0 else "cell"
        rows.append([Paragraph(str(c), S["cellb"] if (col0bold and j == 0 and not (header and i == 0)) else S[sty])
                     for j, c in enumerate(r)])
    t = Table(rows, colWidths=widths, repeatRows=1 if header else 0)
    cmds = [("VALIGN", (0, 0), (-1, -1), "TOP"),
            ("LEFTPADDING", (0, 0), (-1, -1), 6), ("RIGHTPADDING", (0, 0), (-1, -1), 6),
            ("TOPPADDING", (0, 0), (-1, -1), 4.5), ("BOTTOMPADDING", (0, 0), (-1, -1), 4.5),
            ("LINEBELOW", (0, 0), (-1, -1), 0.4, LINE)]
    if header: cmds += [("BACKGROUND", (0, 0), (-1, 0), INK)]
    if zebra:
        for i in range(1 if header else 0, len(rows)):
            if i % 2 == 0: cmds.append(("BACKGROUND", (0, i), (-1, i), BG))
    t.setStyle(TableStyle(cmds))
    return t

def callout(text, col=ACC, bg=None, title=None):
    content = [Paragraph(f"<b>{title}</b>", st("ct", fontName="Sans-B", fontSize=9, textColor=col, spaceAfter=2))] if title else []
    content.append(Paragraph(text, st("cb", fontSize=8.8, leading=12.8, spaceAfter=0)))
    t = Table([[content]], colWidths=[CW])
    t.setStyle(TableStyle([("BACKGROUND", (0, 0), (-1, -1), bg or BG), ("LINEBEFORE", (0, 0), (0, -1), 3, col),
                           ("LEFTPADDING", (0, 0), (-1, -1), 11), ("RIGHTPADDING", (0, 0), (-1, -1), 10),
                           ("TOPPADDING", (0, 0), (-1, -1), 8), ("BOTTOMPADDING", (0, 0), (-1, -1), 8)]))
    return t

def code(lines):
    rows = []
    for l in lines:
        if l.startswith("#"):
            rows.append(Paragraph(f'<font color="#8C96A8">{esc(l)}</font>', S["code"]))
        else:
            rows.append(Paragraph(esc(l) if l else "&nbsp;", S["code"]))
    t = Table([[rows]], colWidths=[CW])
    t.setStyle(TableStyle([("BACKGROUND", (0, 0), (-1, -1), C("#1E2330")),
                           ("LEFTPADDING", (0, 0), (-1, -1), 12), ("TOPPADDING", (0, 0), (-1, -1), 9),
                           ("BOTTOMPADDING", (0, 0), (-1, -1), 9), ("ROUNDEDCORNERS", [5, 5, 5, 5])]))
    return t

def esc(s): return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace(" ", "&nbsp;")

def section(kicker, title):
    return [P(kicker.upper(), "kicker"), P(title, "h1"),
            Table([[""]], colWidths=[40], rowHeights=[2.5],
                  style=[("BACKGROUND", (0, 0), (-1, -1), ACC)], hAlign="LEFT"), Spacer(1, 10)]

def figure(drawing, caption):
    return KeepTogether([drawing, P(caption, "cap")])

def phase_card(num, title, col, deploys, test, cmd, sub="FASE"):
    left = Table([[Paragraph(f'<font size="20" color="#FFFFFF"><b>{num}</b></font>', st("n", alignment=TA_CENTER, leading=24))],
                  [Paragraph(f'<font size="6.5" color="#FFFFFF">{sub}</font>', st("n2", alignment=TA_CENTER, leading=8))]],
                 colWidths=[46])
    left.setStyle(TableStyle([("VALIGN", (0, 0), (-1, -1), "MIDDLE"), ("TOPPADDING", (0, 0), (-1, -1), 0),
                              ("BOTTOMPADDING", (0, 0), (-1, -1), 0)]))
    right = [Paragraph(f"<b>{title}</b>", st("pt", fontName="Sans-B", fontSize=10.5, textColor=col, spaceAfter=3))]
    right += [Paragraph(x, st("pd", fontSize=8.5, leading=12, leftIndent=9, bulletIndent=0, spaceAfter=1), bulletText="•")
              for x in deploys]
    right.append(Spacer(1, 3))
    right.append(Paragraph(f'<font color="#0F7B5F"><b>Prueba al terminar:</b></font> {test}', st("pp", fontSize=8.5, leading=12, spaceAfter=1)))
    right.append(Paragraph(f'<font name="Mono" size="7.8" color="#646B7A">{esc(cmd)}</font>', st("pc", fontSize=8, leading=11, spaceAfter=0)))
    t = Table([[left, right]], colWidths=[52, CW - 52])
    t.setStyle(TableStyle([("BACKGROUND", (0, 0), (0, 0), col), ("BACKGROUND", (1, 0), (1, 0), WHITE),
                           ("BOX", (0, 0), (-1, -1), 0.6, LINE), ("VALIGN", (0, 0), (0, 0), "MIDDLE"),
                           ("VALIGN", (1, 0), (1, 0), "TOP"),
                           ("LEFTPADDING", (1, 0), (1, 0), 11), ("RIGHTPADDING", (1, 0), (1, 0), 10),
                           ("TOPPADDING", (0, 0), (-1, -1), 8), ("BOTTOMPADDING", (0, 0), (-1, -1), 8)]))
    return KeepTogether([t, Spacer(1, 7)])

# ------------------------------------------------------------------ páginas: portada y pie
def on_cover(c, doc):
    c.saveState()
    c.setFillColor(INK); c.rect(0, H - 118 * mm, W, 118 * mm, stroke=0, fill=1)
    # franjas de capas
    sw = W / 4
    for i, col in enumerate([L1, L2, L3, L4]):
        c.setFillColor(col); c.rect(i * sw, H - 118 * mm - 5, sw, 5, stroke=0, fill=1)
    c.setFillColor(C("#7FD1D8")); c.setFont("Sans-B", 9)
    c.drawString(M, H - 30 * mm, "DOCUMENTO TÉCNICO · DESPLIEGUE EN KUBERNETES")
    c.setFillColor(WHITE); c.setFont("Sans-B", 27)
    c.drawString(M, H - 46 * mm, "Arquitectura de seguridad")
    c.drawString(M, H - 57 * mm, "corporativa open source")
    c.setFont("Sans", 13); c.setFillColor(C("#C9CFDA"))
    c.drawString(M, H - 70 * mm, "Proceso de implementación, máquinas implicadas")
    c.drawString(M, H - 76.5 * mm, "y pasos del despliegue")
    # mini diagrama de capas en la portada
    labels = [("Perímetro", L1), ("Red interna", L2), ("SOC", L3), ("DevSecOps", L4)]
    bx, by, bw_, bh_ = M, H - 106 * mm, 38 * mm, 11 * mm
    for i, (l, col) in enumerate(labels):
        x = bx + i * (bw_ + 4 * mm)
        c.setFillColor(col); c.roundRect(x, by, bw_, bh_, 4, stroke=0, fill=1)
        c.setFillColor(WHITE); c.setFont("Sans-B", 9); c.drawCentredString(x + bw_ / 2, by + bh_ / 2 - 3, l)
    c.setFont("Sans", 8.5); c.setFillColor(GREY)
    c.drawString(M, 16 * mm, "15 de diciembre de 2026  ·  Proyecto total_sec  ·  k8s/deploy.sh")
    c.restoreState()

def on_page(c, doc):
    c.saveState()
    c.setStrokeColor(LINE); c.setLineWidth(0.5)
    c.line(M, H - 12 * mm, W - M, H - 12 * mm)
    c.setFont("Sans", 7.2); c.setFillColor(GREY)
    c.drawString(M, H - 10 * mm, "Arquitectura de seguridad corporativa · Despliegue en Kubernetes")
    c.drawRightString(W - M, 10 * mm, f"{doc.page}")
    sw = 14
    for i, col in enumerate([L1, L2, L3, L4]):
        c.setFillColor(col); c.rect(W - M - 4 * sw + i * sw, H - 10.6 * mm, sw - 2, 2.4, stroke=0, fill=1)
    c.restoreState()

# ------------------------------------------------------------------ contenido
def build():
    story = []
    # --- PORTADA (texto bajo la cabecera dibujada)
    story.append(Spacer(1, 112 * mm))
    story.append(P("Este documento explica cómo se ha traducido la arquitectura de seguridad del documento "
                   "de referencia a un despliegue en <b>Kubernetes</b>: qué máquinas intervienen, cómo se conectan, "
                   "cómo se protegen entre sí y en qué orden se ponen en marcha con el script <b>deploy.sh</b>.", "lead"))
    story.append(Spacer(1, 10))
    kpis = [("4", "capas"), ("12", "herramientas"), ("13", "zonas (namespaces)"), ("8", "máquinas (perfil ha)"), ("7", "fases")]
    cells = [[Paragraph(f'<font size="22" color="#0E7C86"><b>{n}</b></font>', st("k", alignment=TA_CENTER, leading=26, spaceAfter=0)) for n, _ in kpis],
             [Paragraph(l, st("kl", fontSize=7.8, textColor=GREY, alignment=TA_CENTER, spaceAfter=0)) for _, l in kpis]]
    kt = Table(cells, colWidths=[CW / 5] * 5)
    kt.setStyle(TableStyle([("BACKGROUND", (0, 0), (-1, -1), BG), ("LINEAFTER", (0, 0), (-2, -1), 0.6, WHITE),
                            ("TOPPADDING", (0, 0), (-1, 0), 10), ("BOTTOMPADDING", (0, -1), (-1, -1), 10)]))
    story.append(kt)
    story.append(Spacer(1, 14))
    story.append(P("Contenido", "h3"))
    toc = [("1", "Resumen y proceso seguido"), ("2", "Arquitectura desplegada"), ("3", "Máquinas implicadas"),
           ("4", "Interconexiones y flujos de red"), ("5", "Ciclo DevSecOps"), ("6", "Pasos del despliegue"),
           ("7", "Cómo ejecutarlo"), ("8", "Pendientes y límites")]
    story.append(table([[a, b] for a, b in toc], [22, CW - 22], header=False, zebra=False, col0bold=True))
    story.append(PageBreak())

    # --- 1. RESUMEN Y PROCESO
    story += section("1 · Resumen", "Qué se ha hecho y cómo")
    story.append(P("El punto de partida es el documento <i>Arquitectura de seguridad corporativa open source</i>, que "
                   "describe 12 herramientas de código abierto en 4 capas (perímetro, red interna, SOC y DevSecOps), "
                   "la tabla de flujos que el firewall debe permitir y una hoja de ruta en 6 pasos. A partir de él "
                   "se ha construido, en la carpeta <b>k8s/</b>, todo lo necesario para levantar esa arquitectura "
                   "en un clúster Kubernetes con un único comando."))
    story.append(P("Proceso seguido", "h2"))
    story.append(figure(diag_proceso(), "Figura 1 · Las seis etapas del trabajo, del análisis del documento a la validación."))
    story.append(P("Decisiones de diseño", "h2"))
    story.append(table([
        ["Decisión", "Por qué"],
        ["Cada VLAN del documento es un <b>namespace</b> y cada tipo de máquina, un <b>nodo etiquetado</b>",
         "Permite separar zonas igual que OPNsense y fijar cada servicio en la máquina de su zona."],
        ["<b>Calico</b> con <i>default-deny</i> en todas las zonas",
         "Replica dentro del clúster la regla «entre zonas todo prohibido salvo lo permitido»."],
        ["<b>OPNsense</b> fuera del clúster",
         "Es un sistema FreeBSD dedicado; va en 2 equipos con CARP delante del clúster (anexo de reglas)."],
        ["<b>OpenBao</b> se adelanta a la fase 4", "Restic lee de él las credenciales del repositorio de copias."],
        ["Se añade <b>Kyverno</b>", "Es quien hace cumplir «el despliegue rechaza imágenes no firmadas» de Cosign."],
        ["<b>CoreDNS</b> resuelve <i>*.corp.local</i> hacia BunkerWeb",
         "Todo el tráfico web, también el interno, pasa por el WAF y usa el mismo certificado."],
        ["Port-forward como acceso de administración", "En el laboratorio sustituye a la VPN + bastión del documento."],
    ], [CW * 0.45, CW * 0.55]))
    story.append(Spacer(1, 10))
    story.append(callout("Los ficheros se han validado (sintaxis del script y renderizado de las 18 plantillas YAML/JSON), "
                         "pero el despliegue <b>no se ha ejecutado</b>: el equipo de trabajo tiene 3 GB de RAM y la "
                         "arquitectura completa necesita unos 14 GB. Ver la sección 8.",
                         L1, L1b, "Estado"))
    story.append(PageBreak())

    # --- 2. ARQUITECTURA
    story += section("2 · Arquitectura", "Arquitectura desplegada")
    story.append(P("El tráfico de Internet atraviesa OPNsense y llega únicamente a BunkerWeb. El resto de servicios "
                   "vive en zonas internas, cada una aislada por defecto. Las capas SOC y DevSecOps no están en el "
                   "camino del tráfico: vigilan y abastecen a todas las demás."))
    story.append(figure(diag_arquitectura(), "Figura 2 · Capas, zonas (namespaces) y componentes desplegados."))
    story.append(PageBreak())

    # --- 3. MÁQUINAS
    story += section("3 · Máquinas", "Máquinas implicadas")
    story.append(P("El script admite dos perfiles. En el perfil <b>ha</b> cada zona tiene su propia máquina, como en el "
                   "documento: tres nodos de servidores para la alta disponibilidad de Keycloak (2 réplicas) y OpenBao "
                   "(3 réplicas), y los runners en una máquina separada que no admite otras cargas. Todas las máquinas "
                   "llevan el agente de Wazuh y Suricata: «una máquina sin agente es un punto ciego»."))
    story.append(figure(diag_maquinas_ha(), "Figura 3 · Perfil ha: 1 nodo de control y 7 workers, uno por zona (~28 GB de RAM)."))
    story.append(P("Perfil lab", "h3"))
    story.append(P("Para pruebas, un único worker recibe todas las etiquetas de zona. La separación entre zonas sigue "
                   "existiendo, pero solo a nivel lógico (NetworkPolicies)."))
    story.append(figure(diag_maquinas_lab(), "Figura 4 · Perfil lab: 1 nodo de control y 1 worker (~14 GB de RAM)."))
    story.append(CondPageBreak(200))
    story.append(P("Qué lleva cada máquina", "h2"))
    story.append(table([
        ["Máquina / zona", "Namespaces", "Componentes", "Acceso y otros controles"],
        ["DMZ", "perimetro", "BunkerWeb", "Único publicado (443). Sin token de API de Kubernetes."],
        ["Gestión", "gestion", "Guacamole, guacd, PostgreSQL", "Solo por la VPN. Único origen de SSH/RDP. Graba sesiones."],
        ["Servidores", "identidad, secretos, apps", "Keycloak, OpenBao, aplicación", "Alta disponibilidad; secretos desde OpenBao."],
        ["Bases de datos", "bbdd", "PostgreSQL de la aplicación", "Solo acepta a apps. Disco cifrado con LUKS."],
        ["Backup", "backup", "rest-server", "Append-only: nadie puede borrar copias desde los clientes."],
        ["Seguridad", "wazuh, soc", "Wazuh, Shuffle", "Recibe agentes (1514/1515) y syslog (514)."],
        ["Desarrollo", "desarrollo, pruebas", "GitLab CE, entorno de pruebas", "Login con Keycloak; auditoría a Wazuh."],
        ["Runners", "runners, despliegue", "Runners de CI y de producción", "Taint dedicado; sin acceso a apps ni bbdd."],
        ["Todas", "sensores", "Agente Wazuh, Suricata", "DaemonSet con acceso al host (FIM, registros)."],
    ], [CW * 0.15, CW * 0.2, CW * 0.27, CW * 0.38], col0bold=True))
    story.append(Spacer(1, 12))
    story.append(callout("El comando <b>./deploy.sh verificar</b> comprueba la segmentación con conexiones reales: "
                         "apps → bbdd debe funcionar, y runners → bbdd, runners → apps o pruebas → Keycloak deben quedar bloqueados.",
                         L3, L3b, "Cómo se comprueba"))
    story.append(PageBreak())

    # --- 4. INTERCONEXIONES
    story += section("4 · Interconexiones", "Interconexiones y flujos de red")
    story.append(P("Cuatro servicios centrales unen las doce herramientas: Wazuh recibe los registros, Shuffle ejecuta "
                   "la respuesta, Keycloak controla la identidad y OpenBao reparte los secretos. Si uno falla se pierde "
                   "una función en todas las capas, por eso se despliegan en alta disponibilidad en el perfil ha."))
    story.append(figure(diag_hubs(), "Figura 5 · Los cuatro servicios centrales y lo que conectan."))
    story.append(P("Flujos permitidos entre zonas", "h2"))
    story.append(P("Cada zona arranca con <b>default-deny</b> y solo DNS permitido; después se abren estos flujos del documento."))
    story.append(table([
        ["Origen", "Destino", "Puerto", "Para qué"],
        ["Internet", "BunkerWeb", "443 (80 → 443)", "Acceso público a las aplicaciones"],
        ["BunkerWeb", "apps · Keycloak · GitLab", "8080 · 8080 · 80/5050", "Reenvío del tráfico ya filtrado"],
        ["Agentes de Wazuh", "Wazuh manager", "1514 · 1515", "Eventos y alta de agentes"],
        ["OPNsense, red, impresoras", "Wazuh manager", "514/UDP", "Registros de equipos sin agente"],
        ["Wazuh", "Shuffle", "5001 (webhook)", "Alertas para la respuesta automática"],
        ["Shuffle", "Wazuh API · Keycloak · GitLab · OPNsense", "55000 · 8080 · 80 · 443", "Acciones de respuesta"],
        ["Guacamole (guacd)", "Servidores y equipos de red", "22 · 3389 · 5900", "Administración de máquinas"],
        ["Runners, apps, Restic", "OpenBao", "8200", "Obtención de secretos"],
        ["Runners", "GitLab y registro (vía BunkerWeb) · pruebas", "443 · cualquiera", "Trabajos, imágenes, despliegue de prueba y DAST"],
        ["Clientes de Restic", "rest-server", "8000", "Envío de copias cifradas"],
        ["apps", "bbdd", "5432", "Única entrada a las bases de datos"],
    ], [CW * 0.22, CW * 0.31, CW * 0.2, CW * 0.27], col0bold=True))
    story.append(PageBreak())

    # --- 5. DEVSECOPS
    story += section("5 · DevSecOps", "Ciclo de un cambio de código")
    story.append(P("GitLab CE orquesta el ciclo y las demás herramientas se ejecutan como pasos de su pipeline. "
                   "La fase 5 crea un proyecto de ejemplo, <b>root/demo-app</b>, con esta pipeline ya configurada."))
    story.append(figure(diag_pipeline(), "Figura 6 · Recorrido de un cambio de código hasta producción."))
    story.append(table([
        ["Paso", "Qué ocurre en el despliegue", "Si falla"],
        ["SAST y secretos", "Plantillas oficiales de GitLab (<i>Jobs/SAST</i>, <i>Jobs/Secret-Detection</i>)", "Informe en la MR"],
        ["Trivy (código)", "Dependencias, secretos e IaC; genera el SBOM CycloneDX", "Bloquea si hay vulnerabilidades críticas"],
        ["Trivy (imagen)", "Analiza la imagen construida con kaniko", "Bloquea si hay vulnerabilidades críticas"],
        ["ZAP", "Ataque <i>baseline</i> contra la app desplegada en <b>pruebas</b>", "Informe adjunto a la MR"],
        ["Cosign", "Firma con la clave <i>transit/cosign</i> de OpenBao; la pipeline obtiene el token con su ID token (JWT)",
         "Solo en ramas protegidas"],
        ["Producción", "Runner aparte (<i>prod-deploy</i>) con permiso solo en apps; Kyverno verifica la firma",
         "Kyverno rechaza el pod"],
    ], [CW * 0.17, CW * 0.55, CW * 0.28], col0bold=True))
    story.append(PageBreak())

    # --- 6. PASOS DEL DESPLIEGUE
    story += section("6 · Despliegue", "Pasos del despliegue")
    story.append(P("El orden sigue la regla del documento: <b>primero ver, después controlar quién entra y por último "
                   "automatizar</b>. Cada fase se apoya en la anterior y termina con una prueba."))
    story.append(figure(diag_timeline(), "Figura 7 · Fases del despliegue."))
    story.append(phase_card("⚙", "Preparación: herramientas y clúster", INK, [
        "Instala <b>kubectl</b>, <b>helm</b> y <b>kind</b> en <i>~/.local/bin</i>, comprobando el sha256 de cada descarga.",
        "Crea el clúster kind (perfil lab o ha) e instala <b>Calico</b>.",
        "Etiqueta los nodos por zona; en el perfil ha aplica el <i>taint</i> al nodo de runners."],
        "todos los nodos en estado Ready.", "./deploy.sh cluster", sub="PREVIA"))
    story.append(phase_card("0", "Base: zonas, segmentación y secretos", ACC, [
        "13 namespaces, uno por zona, con su nivel de Pod Security.",
        "<i>default-deny</i> + DNS en cada zona y los 25 flujos permitidos.",
        "CA interna y certificado <i>*.corp.local</i>; secretos aleatorios en <i>.estado/secretos.env</i>.",
        "CoreDNS: <i>*.corp.local</i> → BunkerWeb."],
        "las 13 zonas y sus políticas existen (<i>kubectl get netpol -A</i>).", "./deploy.sh fase 0"))
    story.append(phase_card("1", "Visibilidad: Wazuh, agentes y Suricata", L3, [
        "Wazuh oficial (indexer, managers y panel) en la zona de seguridad, con syslog 514 e integración con Shuffle.",
        "DaemonSet con el agente de Wazuh y Suricata (IDS) en todas las máquinas.",
        "Política de retención de 12 meses en el indexer."],
        "listado de agentes conectados (<i>agent_control -l</i>).", "./deploy.sh fase 1"))
    story.append(phase_card("2", "Perímetro: BunkerWeb y producción", L1, [
        "BunkerWeb con ModSecurity + OWASP CRS, TLS, límite de peticiones y antibots.",
        "Aplicación (2 réplicas) y su PostgreSQL de ejemplo.",
        "Los nodos confían en la CA y resuelven el registro de imágenes."],
        "una inyección SQL contra <i>app.corp.local</i> devuelve 403.", "./deploy.sh fase 2"))
    story.append(phase_card("3", "Identidad: Keycloak y Guacamole", L2, [
        "Keycloak con el realm <i>corp</i>: MFA (TOTP) obligatorio, contraseñas de 14 caracteres, protección contra fuerza bruta.",
        "Clientes OIDC para Guacamole, GitLab, OpenBao, Wazuh y Shuffle; cuenta de emergencia local.",
        "Guacamole solo con login de Keycloak; la cuenta <i>guacadmin</i> se elimina."],
        "OIDC publicado por BunkerWeb y consola <i>/admin</i> no publicada.", "./deploy.sh fase 3"))
    story.append(phase_card("4", "Recuperación: OpenBao y Restic", L2, [
        "OpenBao en Raft: se inicializa (5 claves, umbral 3), se desella y se configuran KV, auditoría, "
        "auth kubernetes, auth OIDC y transit.",
        "rest-server append-only y copias diarias de Keycloak, BD, OpenBao, GitLab y grabaciones del bastión."],
        "una copia y una restauración reales de la base de datos.", "./deploy.sh fase 4"))
    story.append(phase_card("5", "Código: GitLab CE y runners", L4, [
        "GitLab con login de Keycloak, registro de imágenes y auditoría hacia Wazuh; registro abierto desactivado.",
        "Dos runners: CI (solo pruebas) y producción (solo ramas protegidas).",
        "OpenBao acepta los ID tokens de la pipeline; proyecto <i>demo-app</i> con la pipeline DevSecOps."],
        "la primera pipeline del proyecto de ejemplo.", "./deploy.sh fase 5"))
    story.append(phase_card("6", "Automatización: Shuffle, Cosign y Kyverno", L3, [
        "Shuffle (backend, frontend, orborus y OpenSearch).",
        "Wazuh envía a Shuffle las alertas de nivel 12 o superior.",
        "Kyverno con la clave pública de Cosign extraída de OpenBao (modo Audit al inicio)."],
        "simulacro de incidente con un flujo de Shuffle (trimestral).", "./deploy.sh fase 6"))
    story.append(CondPageBreak(120))

    # --- 7. CÓMO EJECUTAR
    story += section("7 · Ejecución", "Cómo ejecutarlo")
    story.append(P("Requisitos: Docker accesible para el usuario, <i>git</i>, <i>openssl</i>, <i>python3</i>, "
                   "<i>envsubst</i> y <i>curl</i>. Unos 14 GB de RAM para el perfil lab completo."))
    story.append(code([
        "# 0) Docker para el usuario (una vez; después, volver a iniciar sesión)",
        "sudo systemctl start docker && sudo usermod -aG docker $USER",
        "",
        "cd ~/Desktop/total_sec/k8s",
        "./deploy.sh up                  # todo: clúster + fases 0..6",
        "./deploy.sh up 0 2 3            # por partes, con poca memoria",
        "PROFILE=ha ./deploy.sh up       # 8 máquinas, alta disponibilidad",
        "CLUSTER_MODE=existente ./deploy.sh up   # usar un clúster ya creado",
        "",
        "./deploy.sh verificar           # prueba la segmentación",
        "./deploy.sh acceso              # consolas de administración",
        "./deploy.sh wazuh-hook <url>    # conectar Wazuh con un flujo de Shuffle",
    ]))
    story.append(Spacer(1, 10))
    story.append(KeepTogether([P("Accesos tras el despliegue", "h2"), table([
        ["Servicio", "Dirección", "Cómo se entra"],
        ["Aplicación", "https://app.corp.local", "Público, a través de BunkerWeb"],
        ["Cuenta de usuario (SSO)", "https://sso.corp.local/realms/corp/account", "secadmin + contraseña temporal + TOTP"],
        ["GitLab", "https://gitlab.corp.local", "Botón «Keycloak (SSO + MFA)»"],
        ["Guacamole", "http://localhost:8080/guacamole/", "Port-forward; login con Keycloak"],
        ["Keycloak (admin)", "http://localhost:8180/admin/", "Cuenta de emergencia <i>emergencia</i>"],
        ["OpenBao", "http://localhost:8200/ui/", "Método OIDC, rol sec-admins"],
        ["Wazuh", "https://localhost:8443/", "Port-forward"],
        ["Shuffle", "http://localhost:3001/", "Usuario socadmin"],
    ], [CW * 0.22, CW * 0.43, CW * 0.35], col0bold=True)]))
    story.append(Spacer(1, 6))
    story.append(P("Añada a <i>/etc/hosts</i> la línea <font name='Mono'>127.0.0.1 app.corp.local sso.corp.local "
                   "gitlab.corp.local registry.corp.local</font> e importe en el navegador la CA "
                   "<i>k8s/.estado/ca.crt</i>. Las contraseñas generadas están en <i>k8s/.estado/secretos.env</i>.", "small"))
    story.append(CondPageBreak(160))
    story.append(P("Estructura de ficheros", "h2"))
    story.append(table([
        ["Ruta", "Contenido"],
        ["deploy.sh", "Orquestador: herramientas, clúster, fases, pruebas y accesos"],
        ["cluster/kind-lab.yaml · kind-ha.yaml", "Definición de las máquinas de cada perfil"],
        ["manifests/00-base", "Zonas (namespaces) y NetworkPolicies"],
        ["manifests/10-perimetro · 80-apps", "BunkerWeb · aplicación y BD de ejemplo"],
        ["manifests/20-identidad · 30-gestion", "Keycloak y realm corp · Guacamole"],
        ["manifests/40-secretos · 50-backup", "OpenBao (Helm) · rest-server, CronJobs y scripts de Restic"],
        ["manifests/60-soc", "Sensores, Shuffle, ajustes y políticas de Wazuh"],
        ["manifests/70-devsecops", "GitLab, runners, política de Kyverno"],
        ["ci/", "Pipeline .gitlab-ci.yml y app de ejemplo"],
        ["opnsense/README.md", "VLAN y reglas del firewall perimetral"],
        [".estado/ (se crea)", "CA, secretos y claves de OpenBao: proteger"],
    ], [CW * 0.38, CW * 0.62], col0bold=True))
    story.append(PageBreak())

    # --- 8. PENDIENTES
    story += section("8 · Pendientes", "Pendientes y límites")
    story.append(P("Pasos manuales", "h2"))
    story.append(table([
        ["Tarea", "Dónde"],
        ["Montar OPNsense (2 equipos con CARP), VLAN, reglas, Suricata IPS y API para Shuffle", "opnsense/README.md"],
        ["Repartir las 5 claves de desellado de OpenBao y borrar <i>openbao-init.json</i>; en producción, desellado automático", ".estado/"],
        ["Exigir llave física (WebAuthn) a los administradores con un flujo condicional", "Consola de Keycloak"],
        ["Activar el SSO en el panel de Wazuh y en Shuffle (los clientes ya existen)", "Wazuh / Shuffle"],
        ["Crear los flujos de Shuffle y conectarlos: <i>./deploy.sh wazuh-hook &lt;url&gt;</i>", "Editor de Shuffle"],
        ["Cambiar las credenciales por defecto de Wazuh", "Secretos del namespace wazuh"],
        ["Pasar Kyverno a <i>Enforce</i> tras la primera imagen firmada", "KYVERNO_ACTION=Enforce"],
        ["Configurar la 3.ª copia fuera de la sede (regla 3-2-1)", "OFFSITE_REPO"],
        ["Cifrar con LUKS los discos de los nodos de bases de datos", "Sistema operativo"],
    ], [CW * 0.72, CW * 0.28]))
    story.append(Spacer(1, 10))
    story.append(P("Puntos sin probar en un clúster real", "h2"))
    story += bullets([
        "Rutas y nombres del repositorio oficial <b>wazuh-kubernetes</b> (scripts de certificados, ficheros de configuración, etiquetas y nombres de los pods).",
        "<b>Shuffle</b> en Kubernetes es la pieza menos madura: si da problemas, puede llevarse a una máquina con docker-compose sin cambiar el resto.",
        "Variables de la imagen <b>bunkerweb-all-in-one</b> y de Guacamole 1.5.5, y el valor <i>caCertificates</i> del chart de Kyverno.",
        "La revisión «a cuatro ojos» (el autor no puede aprobar) es de pago en GitLab; en CE se aplica por norma.",
        "OpenVAS, opcional en el documento, no se incluye.",
    ])
    story.append(Spacer(1, 8))
    story.append(P("Mantenimiento (del documento)", "h2"))
    story.append(table([
        ["Frecuencia", "Tarea"],
        ["Diaria", "Revisar las alertas de nivel alto en Wazuh."],
        ["Semanal", "Revisar los resultados de los pipelines y las vulnerabilidades pendientes."],
        ["Mensual", "Aplicar parches, revisar cuentas inactivas en Keycloak y rotar secretos en OpenBao."],
        ["Trimestral", "Prueba de restauración (CronJob <i>restic-prueba-restauracion</i>) y simulacro con Shuffle."],
    ], [CW * 0.18, CW * 0.82], col0bold=True))
    return story

def main():
    doc = BaseDocTemplate(OUT, pagesize=A4, leftMargin=M, rightMargin=M, topMargin=18 * mm, bottomMargin=17 * mm,
                          title="Arquitectura de seguridad corporativa · Despliegue en Kubernetes",
                          author="Proyecto total_sec", subject="Proceso de despliegue, máquinas y pasos")
    frame = Frame(M, 17 * mm, CW, H - 35 * mm, id="f", leftPadding=0, rightPadding=0, topPadding=0, bottomPadding=0)
    cover_frame = Frame(M, 17 * mm, CW, H - 26 * mm, id="c", leftPadding=0, rightPadding=0, topPadding=0, bottomPadding=0)
    doc.addPageTemplates([PageTemplate("cover", [cover_frame], onPage=on_cover, autoNextPageTemplate="body"),
                          PageTemplate("body", [frame], onPage=on_page)])
    doc.build(build())
    print("PDF generado:", OUT)

if __name__ == "__main__":
    main()
