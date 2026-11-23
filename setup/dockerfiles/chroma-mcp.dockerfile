# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT

FROM python:3.12-slim

WORKDIR /workspace

RUN pip install uv --no-cache-dir
# chroma-mcp pins mcp==1.6.0, which still imports pydantic._internal eval_type_backport.
# Pydantic 2.14 removed it. Keep the install on the last Pydantic that provides it.
RUN uv tool install --with 'pydantic<2.14' chroma-mcp

ENV PATH="/root/.local/bin:$PATH"
ENV PYTHONUNBUFFERED=1

COPY LICENSE.TXT THIRD-PARTY-NOTICES.txt /licenses/

VOLUME ["/workspace/chroma_data"]

CMD ["uvx", "--with", "pydantic<2.14", "chroma-mcp", "--client-type", "persistent", "--data-dir", "/workspace/chroma_data"]
