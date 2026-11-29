FROM public.ecr.aws/lambda/python:3.12
COPY requirements.lock ${LAMBDA_TASK_ROOT}/requirements.lock
RUN pip install --no-cache-dir -r ${LAMBDA_TASK_ROOT}/requirements.lock
COPY src/retail_pipeline ${LAMBDA_TASK_ROOT}/retail_pipeline
COPY contracts ${LAMBDA_TASK_ROOT}/contracts
COPY dbt ${LAMBDA_TASK_ROOT}/dbt
ENV DBT_PROFILES_DIR=/var/task/dbt DBT_SEND_ANONYMOUS_USAGE_STATS=false
CMD ["retail_pipeline.aws_runtime.handler"]
