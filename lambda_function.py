import os
import boto3

ecs = boto3.client('ecs', region_name='eu-central-1')
ecr = boto3.client('ecr', region_name='eu-central-1')

CLUSTER_NAME = os.environ.get('ECS_CLUSTER', 'counter-cluster')
SUBNET_ID = os.environ.get('SUBNET_ID', 'subnet-07e18babab8862338')
ECR_REPO_NAME = os.environ.get('ECR_REPO_NAME', 'counter-repo')
IMAGE_TAG = os.environ.get('IMAGE_TAG', 'latest')

TASK_DEFINITIONS = {
    "XS": os.environ.get('TASK_DEF_XS', 'counter-task-xs'),
    "S":  os.environ.get('TASK_DEF_S', 'counter-task-s')
}

def check_image_exists(repo_name, image_tag):
    """Checks if the Docker image exists in the ECR repository."""
    try:
        response = ecr.describe_images(
            repositoryName=repo_name,
            imageIds=[{'imageTag': image_tag}]
        )
        return len(response.get('imageDetails', [])) > 0
    except ecr.exceptions.ImageNotFoundException:
        return False
    except Exception as e:
        print(f"Error checking ECR image: {e}")
        return False

def lambda_handler(event, context):
    trigger = event.get("trigger", "").upper()
    config_size = event.get("config", "XS").upper()
    
    if trigger == "START":
        if config_size not in TASK_DEFINITIONS:
            return {"statusCode": 400, "body": f"Invalid config '{config_size}'. Use 'XS' or 'S'."}

        if not check_image_exists(ECR_REPO_NAME, IMAGE_TAG):
            msg = f"Image '{ECR_REPO_NAME}:{IMAGE_TAG}' not found in ECR. Aborting Fargate task start."
            print(msg)
            return {"statusCode": 404, "body": msg}

        selected_task_def = TASK_DEFINITIONS[config_size]
        response = ecs.run_task(
            cluster=CLUSTER_NAME,
            taskDefinition=selected_task_def,
            launchType='FARGATE',
            networkConfiguration={
                'awsvpcConfiguration': {
                    'subnets': [SUBNET_ID],
                    'securityGroups': [
                        'sg-0eb28192105c8e01b',
                        'sg-049a18c2106caf80d'
                    ],
                    'assignPublicIp': 'ENABLED'
                }
            }
        )
        task_arn = response['tasks'][0]['taskArn']
        print(f"Started {config_size} task ARN: {task_arn}")
        return {"statusCode": 200, "body": f"Fargate Task ({config_size}) started: {task_arn}"}
        
    elif trigger == "END":
        tasks = ecs.list_tasks(cluster=CLUSTER_NAME, desiredStatus='RUNNING')['taskArns']
        pending = ecs.list_tasks(cluster=CLUSTER_NAME, desiredStatus='PENDING')['taskArns']
        all_tasks = tasks + pending
        
        if not all_tasks:
            return {"statusCode": 200, "body": "No running or pending tasks found."}
            
        for task_arn in all_tasks:
            ecs.stop_task(cluster=CLUSTER_NAME, task=task_arn, reason='Killed by Lambda END trigger')
        return {"statusCode": 200, "body": f"Task(s) stopped: {all_tasks}"}

    return {"statusCode": 400, "body": "Invalid trigger. Use {'trigger': 'START', 'config': 'XS'} or {'trigger': 'END'}."}